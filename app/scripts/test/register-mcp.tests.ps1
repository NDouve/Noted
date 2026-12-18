# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (written for Pester 3.4, which Windows PowerShell 5.1 ships)
  for the MCP copy in register-mcp.ps1 and package-windows.ps1, and for\n  register-mcp.ps1 writing the Claude desktop configuration.

.DESCRIPTION
  Everything runs under $TestDrive: the scripts are copied into a fake app
  folder, $env:LOCALAPPDATA points into $TestDrive, and flutter and dart are
  replaced by functions. The real `claude` CLI is never called
  (register-mcp.ps1 runs with -PrintOnly). A held file is one opened with a
  FileStream that shares Read and Delete, like a running exe: it can be read
  and renamed, so only the script's write probe stops a refresh.

  Run: Invoke-Pester app\scripts\test\register-mcp.tests.ps1
#>
$scripts = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'ScratchGuard.ps1')
$script:realBefore = Get-RealTargetSnapshot
# For the last Describe: no program this run started may have left a Windows
# dialog event naming a scratch path.
$script:suiteStart = Get-Date


function New-Exe([string]$Path, [string]$Content) {
  New-Item -ItemType Directory -Force (Split-Path -Parent $Path) | Out-Null
  [IO.File]::WriteAllText($Path, $Content)
}

function Hold([string]$Path) {
  New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'Read, Delete'))
}

# The "command" the script printed for Claude desktop.
function Get-PrintedCommand([string]$Out) {
  if ($Out -notmatch '"command":\s+"([^"]+)"') { throw "no command in: $Out" }
  $Matches[1].Replace('\\', '\')
}

function Read-Text([string]$Path) { [IO.File]::ReadAllText($Path) }

# Every target parameter of register-mcp.ps1, under one scratch folder, with a
# fake `claude` that logs to <scratch>\fakebin\claude.log.
# Runs register-mcp.ps1 under the scratch guard and returns its output as one
# text. When it throws, the output it printed before is added to the message
# (the tests that expect a throw still match on the message), so a failure
# shows what the script said.
function Invoke-RegisterScript([hashtable]$Params, [string]$Reg, [string]$App) {
  $all = New-Object Collections.ArrayList
  try {
    Invoke-ScratchScript $Reg $Params $App | ForEach-Object { [void]$all.Add("$_"); $_ } | Out-String -Width 4000
  } catch {
    throw ($_.Exception.Message + "`n--- output before ---`n" + ($all -join "`n"))
  }
}

function Get-RegisterTargets([string]$App) {
  @{
    AppData         = Join-Path $App 'roaming'
    LocalAppData    = Join-Path $App 'local'
    ClaudeCommand   = New-FakeClaude (Join-Path $App 'fakebin')
    ClaudeConfigDir = Join-Path $App 'claudecfg'
  }
}

foreach ($name in 'mcp-install.ps1') {
  Describe "Install-McpServer in $name" {
    BeforeEach {
      $ErrorActionPreference = 'Stop'  # as the scripts run
      Import-ScriptFunction (Join-Path $scripts $name)
      $script:InstallHook = $null
      $global:TestHeld = @()
      $script:procs = @()
      $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
      $script:local = Join-Path $script:root 'local'
      $script:mcp = Join-Path $script:local 'Noted\mcp'
      $script:stable = Join-Path $script:mcp 'noted_mcp.exe'
      $script:probe = Join-Path $script:root 'probe'
      $script:v1 = Join-Path $script:root 'src\v1\noted_mcp.exe'
      $script:v2 = Join-Path $script:root 'src\v2\noted_mcp.exe'
      New-FakeMcpServer $script:v1 '0.1.0' 'one'
      New-FakeMcpServer $script:v2 '0.2.0' 'two'
    }
    AfterEach {
      $script:InstallHook = $null
      foreach ($h in @($global:TestHeld)) { try { $h.Dispose() } catch { } }
      $global:TestHeld = @()
      foreach ($p in @($script:procs)) { Stop-ScratchExe $p }
    }

    # Every call names the source and the root, as the scratch guard requires.
    function Invoke-Install([string]$Src, [string]$Ver = '', [int]$Wait = 60) {
      # Without a version given, the one the source reports is expected (every
      # install needs one, V).
      if (-not $PSBoundParameters.ContainsKey('Ver')) { $Ver = Get-Served $Src }
      Install-McpServer $Src $script:local -ExpectVersion $Ver -LockWait $Wait -ProbeRoot $script:probe -ProbeTimeout 3 6>&1
    }
    function Quote-Ps([string]$Path) { $Path.Replace("'", "''") }
    function Get-Said($Out) { ($Out | Out-String -Width 4000) }
    function Get-Returned($Out) { @($Out | Where-Object { $_ -is [string] }) }
    function Test-SameFile([string]$A, [string]$B) { (Get-FileHash -LiteralPath $A).Hash -eq (Get-FileHash -LiteralPath $B).Hash }
    function Get-Served([string]$Exe) {
      $r = Get-McpServerVersion $Exe (Join-Path $script:root ('p' + [guid]::NewGuid().ToString('N'))) 5
      if ($r.Ok) { $r.Version }
    }
    function Get-Mcp([string]$Filter) { @(Get-ChildItem -LiteralPath $script:mcp -Filter $Filter -Force -ErrorAction SilentlyContinue) }
    function Get-Leftover { @(Get-ChildItem -LiteralPath $script:mcp -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^noted_mcp\.(new|old)-[0-9a-f]{32}\.exe$|^noted_mcp\.exe\.tmp$|~RF' }) }
    function Hold-File([string]$Path, [string]$Share) {
      $h = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]$Share)
      $global:TestHeld += $h
      $h
    }
    function Release-Held { foreach ($h in @($global:TestHeld)) { $h.Dispose() }; $global:TestHeld = @() }
    function Start-Running([string]$Exe) { $p = Start-ScratchExe $Exe; $script:procs += $p; $p }
    function New-Aside([string]$From) {
      # What a kill between steps 5b and 5c leaves: the old copy under an aside name.
      Move-Item -LiteralPath $From (Join-Path $script:mcp "noted_mcp.old-$([guid]::NewGuid().ToString('N')).exe")
    }

    It 'returns null without a LOCALAPPDATA root' {
      Install-McpServer $script:v1 '' 6>$null | Should BeNullOrEmpty
    }

    It 'makes the first copy, which answers as the server' {
      $out = Invoke-Install $script:v1 '0.1.0'
      Get-Returned $out | Should Be $script:stable
      Test-SameFile $script:stable $script:v1 | Should Be $true
      Get-Said $out | Should Match 'Installed MCP server 0\.1'
      Get-Leftover | Should BeNullOrEmpty
      Test-Path (Join-Path $script:mcp 'noted_mcp.install.lock') | Should Be $false
    }

    It 'replaces a running exe, which keeps running, and a later install deletes the aside' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      $out = Invoke-Install $script:v2 '0.2.0'
      Get-Returned $out | Should Be $script:stable
      Test-SameFile $script:stable $script:v2 | Should Be $true
      Get-Served $script:stable | Should Be '0.2.0'
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 1
      $p.HasExited | Should Be $false
      Stop-ScratchExe $p
      $script:procs = @()
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
      Get-Leftover | Should BeNullOrEmpty
    }

    foreach ($share in 'Read', 'None') {
      It "keeps a copy that is held with FileShare.$share, says so, and leaves no staged copy" {
        Invoke-Install $script:v1 '0.1.0' | Out-Null
        Hold-File $script:stable $share | Out-Null
        $out = Invoke-Install $script:v2 '0.2.0'
        Release-Held
        # The kept copy is 0.1, not the expected 0.2 (and a copy held with no
        # sharing cannot be started to be checked): no path (R-3).
        Get-Returned $out | Should BeNullOrEmpty
        Get-Said $out | Should Match 'NOT refreshed'
        Test-SameFile $script:stable $script:v1 | Should Be $true
        Get-Leftover | Should BeNullOrEmpty
      }
    }

    It 'returns a kept copy only if it can be checked as the expected server: held with Read yes, with None no (R-3)' {
      $same = Join-Path $script:root 'src\same\noted_mcp.exe'
      New-FakeMcpServer $same '0.2.0' 'two, rebuilt'
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Hold-File $script:stable 'Read' | Out-Null
      $out = Invoke-Install $same '0.2.0'
      Release-Held
      Get-Said $out | Should Match 'NOT refreshed'
      Get-Returned $out | Should Be $script:stable
      Hold-File $script:stable 'None' | Out-Null
      $out = Invoke-Install $same '0.2.0'
      Release-Held
      Get-Said $out | Should Match 'NOT refreshed'
      Get-Returned $out | Should BeNullOrEmpty
    }

    It 'returns no path when the copy kept after a failed move is not the expected version (R-3)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5a2') { Hold-File ((Get-Mcp 'noted_mcp.new-*.exe')[0].FullName) 'Read' | Out-Null } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Release-Held
      Get-Said $out | Should Match 'put back'
      Get-Returned $out | Should BeNullOrEmpty
      Test-SameFile $script:stable $script:v1 | Should Be $true
    }

    It 'keeps the old copy when the staged copy cannot be moved (hold after the probe)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '2') { Hold-File ((Get-Mcp 'noted_mcp.new-*.exe')[0].FullName) 'Read' | Out-Null } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Release-Held
      Get-Said $out | Should Match 'NOT refreshed'
      Get-Returned $out | Should BeNullOrEmpty
      Test-SameFile $script:stable $script:v1 | Should Be $true
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
      # The next install sweeps what the hold left.
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Test-SameFile $script:stable $script:v2 | Should Be $true
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'puts the old copy back when the new one cannot take the name (hold after the pre-flight)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5a2') { Hold-File ((Get-Mcp 'noted_mcp.new-*.exe')[0].FullName) 'Read' | Out-Null } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Release-Held
      # The old copy is back at the name, but it is 0.1, not the expected 0.2 (R-3).
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'put back'
      Test-SameFile $script:stable $script:v1 | Should Be $true
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
    }

    It 'prints the repair command when the aside cannot be put back, and the next install repairs' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s)
        if ($s -eq '5a2') { Hold-File ((Get-Mcp 'noted_mcp.new-*.exe')[0].FullName) 'Read' | Out-Null }
        if ($s -eq '5b') { Hold-File ((Get-Mcp 'noted_mcp.old-*.exe')[0].FullName) 'Read' | Out-Null }
      }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      $aside = (Get-Mcp 'noted_mcp.old-*.exe')[0].FullName
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match ([regex]::Escape("Move-Item -LiteralPath '$aside' -Destination '$($script:stable)'"))
      Test-Path $script:stable | Should Be $false
      Release-Held
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Test-SameFile $script:stable $script:v2 | Should Be $true
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'keeps a file another program put at the name before the new copy was moved in' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5b') { [IO.File]::WriteAllText($script:stable, 'someone else') } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Said $out | Should Match 'another program put a file'
      # The previous copy can be put back: the command is printed (R-4).
      $aside = (Get-Mcp 'noted_mcp.old-*.exe')[0].FullName
      Get-Said $out | Should Match ([regex]::Escape("Move-Item -LiteralPath '$aside' -Destination '$($script:stable)'"))
      # Not a copy that was checked as the server: no path comes back (R-3).
      Get-Returned $out | Should BeNullOrEmpty
      [IO.File]::ReadAllText($script:stable) | Should Be 'someone else'
      (Get-Mcp 'noted_mcp.new-*.exe').Count | Should Be 0
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 1
    }

    It 'keeps the unexpected bytes, puts the previous copy back and returns no path when the file at the name is not the new copy after the move (hash check, R-2)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5c') { [IO.File]::WriteAllText($script:stable, 'swapped after the move') } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      # Version 0.1 is not the expected 0.2, so no path is used; the old copy is
      # nevertheless back at the name for the registrations that point at it.
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'does not match the new server'
      Get-Said $out | Should Match 'version 0\.1\.0, not the expected 0\.2\.0'
      Test-SameFile $script:stable $script:v1 | Should Be $true
      $kept = Get-Mcp 'noted_mcp.unexpected-*.exe'
      $kept.Count | Should Be 1
      [IO.File]::ReadAllText($kept[0].FullName) | Should Be 'swapped after the move'
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
    }

    It 'prints the repair command, naming the aside, when the previous copy cannot be put back after a failed hash check (R-2)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s)
        if ($s -eq '5c') { [IO.File]::WriteAllText($script:stable, 'swapped after the move'); Hold-File ((Get-Mcp 'noted_mcp.old-*.exe')[0].FullName) 'Read' | Out-Null }
      }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      $aside = (Get-Mcp 'noted_mcp.old-*.exe')[0].FullName
      Release-Held
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match ([regex]::Escape("Move-Item -LiteralPath '$aside' -Destination '$($script:stable)'"))
      Test-SameFile $aside $script:v1 | Should Be $true
      [IO.File]::ReadAllText((Get-Mcp 'noted_mcp.unexpected-*.exe')[0].FullName) | Should Be 'swapped after the move'
    }

    It 'does not return a copy another program put at the name while the old copies were probed, and does not lose the working one (R-1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $rival = Join-Path $script:root 'src\rival\noted_mcp.exe'
      New-FakeMcpServer $rival '0.2.0' 'a rival build'
      $script:rival = $rival
      # After the old copies were cleaned up, before the path comes back,
      # another program tries to replace the installed copy (rename it away
      # and put its own at the name).
      $script:InstallHook = { param($s)
        if ($s -eq '6' -or $s -eq 'sweep') {
          try {
            Move-Item -LiteralPath $script:stable -Destination "$($script:stable).moved" -ErrorAction Stop
            Copy-Item -LiteralPath $script:rival $script:stable
          } catch { }
        }
      }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      $returned = @(Get-Returned $out)
      # Either the verified copy is still at the name, or no path comes back.
      if ($returned.Count -gt 0) { Test-SameFile $script:stable $script:v2 | Should Be $true }
      Test-Path "$($script:stable).moved" | Should Be $false
    }

    It 'returns no path when something throws in the middle of an install, and the kept copy is not the expected version (outer catch, R-3)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5a') { throw 'boom' } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Said $out | Should Match 'was NOT installed: boom'
      Get-Returned $out | Should BeNullOrEmpty
    }

    It 'keeps the old copy when a different exe replaces the staged copy between the copy and the hash check (R-5)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      # Same name and version answer as the source, other bytes.
      $other = Join-Path $script:root 'src\other\noted_mcp.exe'
      New-FakeMcpServer $other '0.2.0' 'a different build'
      $script:InstallHook = { param($s) if ($s -eq 'copied') { Copy-Item -LiteralPath $script:otherExe ((Get-Mcp 'noted_mcp.new-*.exe')[0].FullName) -Force } }
      $script:otherExe = $other
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Said $out | Should Match 'does not match the source'
      Test-SameFile $script:stable $script:v1 | Should Be $true
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'sets Status.Ran when there is a root (also when the lock is skipped), and not without one' {
      $st = @{}
      Install-McpServer $script:v1 '' -Status $st 6>$null | Out-Null
      $st.ContainsKey('Ran') | Should Be $false
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $st = @{}
      $lock = New-Object IO.FileStream((Join-Path $script:mcp 'noted_mcp.install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
      try { Install-McpServer $script:v2 $script:local -LockWait 0 -ProbeRoot $script:probe -Status $st 6>$null | Out-Null } finally { $lock.Dispose() }
      $st.Ran | Should Be $true
      $st = @{}
      Install-McpServer (Join-Path $script:root 'src\gone.exe') $script:local -ProbeRoot $script:probe -Status $st 6>$null | Out-Null
      $st.Ran | Should Be $true
    }

    It 'puts a file put at the name between the compare and the rename back at the name, unchecked, and returns no path (R-1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5a2') { [IO.File]::WriteAllText($script:stable, 'competing bytes') } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'was not the copy that was checked'
      [IO.File]::ReadAllText($script:stable) | Should Be 'competing bytes'
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'keeps it as noted_mcp.unexpected-*, which no sweep deletes, when the name is taken again (R-1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s)
        if ($s -eq '5a2') { [IO.File]::WriteAllText($script:stable, 'competing bytes') }
        if ($s -eq 'unexpected') { [IO.File]::WriteAllText($script:stable, 'a third program') }
      }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Returned $out | Should BeNullOrEmpty
      $kept = Get-Mcp 'noted_mcp.unexpected-*.exe'
      $kept.Count | Should Be 1
      [IO.File]::ReadAllText($kept[0].FullName) | Should Be 'competing bytes'
      Remove-Item -LiteralPath $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      (Get-Mcp 'noted_mcp.unexpected-*.exe').Count | Should Be 1
    }

    It 'never deletes an old-* file that does not answer as the server, when it can be neither moved back nor renamed (R-1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s)
        if ($s -eq '5a2') { [IO.File]::WriteAllText($script:stable, 'competing bytes') }
        if ($s -eq 'unexpected') { Hold-File ((Get-Mcp 'noted_mcp.old-*.exe')[0].FullName) 'Read' | Out-Null }
      }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Release-Held
      Get-Returned $out | Should BeNullOrEmpty
      $aside = Get-Mcp 'noted_mcp.old-*.exe'
      $aside.Count | Should Be 1
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Test-SameFile $script:stable $script:v2 | Should Be $true
      $aside = Get-Mcp 'noted_mcp.old-*.exe'
      $aside.Count | Should Be 1
      [IO.File]::ReadAllText($aside[0].FullName) | Should Be 'competing bytes'
    }

    It 'returns no path when another program takes the vacant name first (R-3)' {
      $script:InstallHook = { param($s) if ($s -eq '4') { [IO.File]::WriteAllText($script:stable, 'someone else') } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Returned $out | Should BeNullOrEmpty
      [IO.File]::ReadAllText($script:stable) | Should Be 'someone else'
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'puts the previous copy back before staging, even when the new copy then cannot be moved (R-4)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      New-Aside $script:stable
      $script:InstallHook = { param($s) if ($s -eq '2') { Hold-File ((Get-Mcp 'noted_mcp.new-*.exe')[0].FullName) 'Read' | Out-Null } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Release-Held
      Get-Returned $out | Should BeNullOrEmpty
      Test-SameFile $script:stable $script:v1 | Should Be $true
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
    }

    It 'does not return an existing copy that does not answer as the server, when the source fails' {
      New-Item -ItemType Directory -Force $script:mcp | Out-Null
      New-Exe $script:stable 'a text file'
      $bad = Join-Path $script:root 'bad\noted_mcp.exe'
      New-FakeMcpServer $bad '0.2.0' 'x' 'wrongName'
      $out = Invoke-Install $bad '0.2.0'
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'does not answer as the Noted server'
    }

    It 'registers a mismatch after a restore, and returns no path (the moved file is not what was checked)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      New-Aside $script:stable
      $script:InstallHook = { param($s) if ($s -eq 'restored') { [IO.File]::WriteAllText($script:stable, 'changed after the move') } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'does not match what was moved'
    }

    It 'cannot be replaced between the hash check and the sweep: the check is made through the hold (B1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      # After the check (step 5d), another program tries to replace the copy.
      $script:InstallHook = { param($s) if ($s -eq '5d') { try { [IO.File]::WriteAllText($script:stable, 'changed after the check') } catch { } } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      # Held: the write failed, and the new copy is what comes back.
      Test-SameFile $script:stable $script:v2 | Should Be $true
      Get-Returned $out | Should Be $script:stable
      (Get-Mcp 'noted_mcp.unexpected-*.exe').Count | Should Be 0
    }

    It 'prints the repair command, keeping the previous copy, when the new copy is held with no sharing before it can be checked (B1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:InstallHook = { param($s) if ($s -eq '5c') { Hold-File $script:stable 'None' | Out-Null } }
      $out = Invoke-Install $script:v2 '0.2.0'
      $script:InstallHook = $null
      $aside = (Get-Mcp 'noted_mcp.old-*.exe')[0].FullName
      Release-Held
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match ([regex]::Escape("Move-Item -LiteralPath '$aside' -Destination '$($script:stable)'"))
      Test-SameFile $aside $script:v1 | Should Be $true
    }

    It 'refuses when the package version changed while it waited for the lock (N2)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $script:st = @{}
      $out = Install-McpServer $null $script:local -ExpectVersion '0.1.0' -ProbeRoot $script:probe -ProbeTimeout 3 -Status $script:st -FindSource { $script:st.ExpectVersion = '0.2.0'; $script:v1 } 6>&1
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'changed while'
      Test-SameFile $script:stable $script:v1 | Should Be $true
    }

    It 'takes the expected version from the finder through Status (R-2)' {
      $script:st = @{}
      $out = Install-McpServer $null $script:local -ProbeRoot $script:probe -ProbeTimeout 3 -Status $script:st -FindSource { $script:st.ExpectVersion = '0.5.0'; $script:v2 } 6>&1
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'is version 0.2.0, expected 0.5.0'
      Test-Path $script:stable | Should Be $false
    }

    It 'returns no path, and says the MCP server was not installed, when a rejected source meets no copy (R-3)' {
      $bad = Join-Path $script:root 'bad\noted_mcp.exe'
      New-FakeMcpServer $bad '0.2.0' 'x' 'wrongName'
      $out = Invoke-Install $bad '0.2.0'
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'was NOT installed'
      Get-Said $out | Should Not Match 'existing copy is untouched'
      Get-Said $out | Should Match 'no previous copy'
    }

    It 'prints the repair command, with a quote in the path doubled, when the only aside does not answer (N4, N7)' {
      $local = Join-Path $script:root "it's\local"
      $mcp = Join-Path $local 'Noted\mcp'
      New-Item -ItemType Directory -Force $mcp | Out-Null
      $aside = Join-Path $mcp "noted_mcp.old-$('c' * 32).exe"
      New-Exe $aside 'a text file: it does not answer as the server'
      $bad = Join-Path $script:root 'bad\noted_mcp.exe'
      New-FakeMcpServer $bad '0.2.0' 'x' 'wrongName'
      $out = Install-McpServer $bad $local -ProbeRoot $script:probe -ProbeTimeout 3 6>&1
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match ([regex]::Escape("Move-Item -LiteralPath '$(Quote-Ps $aside)' -Destination '$(Quote-Ps (Join-Path $mcp 'noted_mcp.exe'))'"))
    }

    It 'keeps the old copy when the new one fails its probe: silent, wrong name, wrong version, not a program' {
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      $bad = Join-Path $script:root 'bad'
      New-FakeMcpServer (Join-Path $bad 'silent.exe') '0.2.0' 'x' 'silent'
      New-FakeMcpServer (Join-Path $bad 'wrongname.exe') '0.2.0' 'x' 'wrongName'
      New-FakeMcpServer (Join-Path $bad 'wrongversion.exe') '0.9.0' 'x'
      New-Exe (Join-Path $bad 'text.exe') 'not a program'
      foreach ($f in 'silent', 'wrongname', 'wrongversion', 'text') {
        $out = Invoke-Install (Join-Path $bad "$f.exe") '0.2.0'
        Get-Returned $out | Should Be $script:stable
        Get-Said $out | Should Match 'NOT refreshed'
        Test-SameFile $script:stable $script:v2 | Should Be $true
        Get-Leftover | Should BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $script:probe -ErrorAction SilentlyContinue).Count | Should Be 0
      }
    }

    It 'installs without an expected version when none is given' {
      Invoke-Install $script:v2 | Out-Null
      Test-SameFile $script:stable $script:v2 | Should Be $true
    }

    It 'puts the copy back from an aside when there is none, and installs the new one when the source is good' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      New-Aside $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Test-SameFile $script:stable $script:v2 | Should Be $true
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'restores the newest aside that answers when the source fails its probe' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      New-Aside $script:stable
      $bad = Join-Path $script:root 'bad\noted_mcp.exe'
      New-FakeMcpServer $bad '0.2.0' 'x' 'wrongName'
      $out = Invoke-Install $bad '0.1.0'
      Get-Returned $out | Should Be $script:stable
      Test-SameFile $script:stable $script:v1 | Should Be $true
      Get-Said $out | Should Match 'Restored'
    }

    It 'does not fall back to an installed copy that is not the expected version either (R-3)' {
      # The package declares 0.7.0; its exe reports 0.1; an identical 0.1 is installed.
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $out = Invoke-Install $script:v1 '0.7.0'
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'expected 0\.7\.0'
      Get-Said $out | Should Match 'is version 0\.1, not the expected 0\.7\.0'
      Test-SameFile $script:stable $script:v1 | Should Be $true
    }

    It 'restores the aside when the source is missing or its search throws, and says what to do when there is none' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      New-Aside $script:stable
      $out = Install-McpServer $null $script:local -FindSource { throw 'no exe here' } -ProbeRoot $script:probe -ProbeTimeout 3 6>&1
      Get-Returned $out | Should Be $script:stable
      Test-SameFile $script:stable $script:v1 | Should Be $true
      Remove-Item -LiteralPath $script:stable
      Get-Mcp 'noted_mcp.old-*.exe' | Remove-Item
      $out = Install-McpServer (Join-Path $script:root 'src\gone.exe') $script:local -ProbeRoot $script:probe 6>&1
      Get-Returned $out | Should BeNullOrEmpty
      Get-Said $out | Should Match 'no previous copy'
    }

    It 'skips when another install holds the lock, and changes nothing' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $lock = New-Object IO.FileStream((Join-Path $script:mcp 'noted_mcp.install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
      try { $out = Invoke-Install $script:v2 '0.2.0' 0 } finally { $lock.Dispose() }
      Get-Said $out | Should Match 'Another install'
      # The kept copy is 0.1, not the expected 0.2: no path (R-3).
      Get-Returned $out | Should BeNullOrEmpty
      Test-SameFile $script:stable $script:v1 | Should Be $true
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'does not delete an aside that was replaced after it was probed, and keeps the bytes found (R-3)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Stop-ScratchExe $p
      $script:procs = @()
      $script:InstallHook = { param($s)
        if ($s -eq 'probed') { [IO.File]::WriteAllText((Get-Mcp 'noted_mcp.old-*.exe')[0].FullName, 'competing bytes') }
      }
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      $script:InstallHook = $null
      $kept = Get-Mcp 'noted_mcp.unexpected-*.exe'
      $kept.Count | Should Be 1
      [IO.File]::ReadAllText($kept[0].FullName) | Should Be 'competing bytes'
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
      (Get-Mcp 'noted_mcp.gone-*.exe').Count | Should Be 0
    }

    It 'keeps the bytes put at the private name between the rename and the delete, and holds the file while it is hashed (B1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Stop-ScratchExe $p
      $script:procs = @()
      # Before the hold: other bytes appear at the private name.
      $script:InstallHook = { param($s)
        if ($s -eq 'gone') { [IO.File]::WriteAllText((Get-Mcp 'noted_mcp.gone-*.exe')[0].FullName, 'bytes put during the delete') }
        # After the hash, while held: a write must fail.
        if ($s -eq 'gone-hashed') { try { [IO.File]::WriteAllText((Get-Mcp 'noted_mcp.gone-*.exe')[0].FullName, 'too late') } catch { } }
      }
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      $script:InstallHook = $null
      $kept = Get-Mcp 'noted_mcp.unexpected-*.exe'
      $kept.Count | Should Be 1
      [IO.File]::ReadAllText($kept[0].FullName) | Should Be 'bytes put during the delete'
      (Get-Mcp 'noted_mcp.gone-*.exe').Count | Should Be 0
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
    }

    It 'leaves the changed bytes on disk when they cannot be renamed to unexpected-*, and the next sweep turns them into an aside (B2)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Stop-ScratchExe $p
      $script:procs = @()
      $script:InstallHook = { param($s)
        if ($s -eq 'gone') { [IO.File]::WriteAllText((Get-Mcp 'noted_mcp.gone-*.exe')[0].FullName, 'bytes that must survive') }
        # The rename to unexpected-* cannot happen: another program holds the file.
        if ($s -eq 'mismatch-closed') { Hold-File ((Get-Mcp 'noted_mcp.gone-*.exe')[0].FullName) 'None' | Out-Null }
      }
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      $script:InstallHook = $null
      Release-Held
      $left = Get-Mcp 'noted_mcp.gone-*.exe'
      $left.Count | Should Be 1
      [IO.File]::ReadAllText($left[0].FullName) | Should Be 'bytes that must survive'
      # The next install turns it into an aside and, as it does not answer as the server, keeps it.
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      (Get-Mcp 'noted_mcp.gone-*.exe').Count | Should Be 0
      $aside = Get-Mcp 'noted_mcp.old-*.exe'
      $aside.Count | Should Be 1
      [IO.File]::ReadAllText($aside[0].FullName) | Should Be 'bytes that must survive'
    }

    It 'does not let bytes be put at the private name after it was hashed (B1)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Stop-ScratchExe $p
      $script:procs = @()
      $script:InstallHook = { param($s)
        if ($s -eq 'gone-hashed') { try { [IO.File]::WriteAllText((Get-Mcp 'noted_mcp.gone-*.exe')[0].FullName, 'too late') } catch { $script:blocked = $true } }
      }
      $script:blocked = $false
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      $script:InstallHook = $null
      $script:blocked | Should Be $true
      (Get-Mcp 'noted_mcp.unexpected-*.exe').Count | Should Be 0
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
      (Get-Mcp 'noted_mcp.gone-*.exe').Count | Should Be 0
    }

    It 'turns a leftover gone-* file back into an aside, and deletes it only after a probe says it is the server (N4)' {
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      $good = Join-Path $script:mcp "noted_mcp.gone-$('a' * 32).exe"
      $bad = Join-Path $script:mcp "noted_mcp.gone-$('b' * 32).exe"
      Copy-Item -LiteralPath $script:v1 $good
      [IO.File]::WriteAllText($bad, 'not a server')
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      (Get-Mcp 'noted_mcp.gone-*.exe').Count | Should Be 0
      $left = Get-Mcp 'noted_mcp.old-*.exe'
      $left.Count | Should Be 1
      [IO.File]::ReadAllText($left[0].FullName) | Should Be 'not a server'
    }

    It 'puts a file back to an old-* name when it cannot be held to be deleted, and leaves no gone-* file (N4)' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      # The old copy still runs: a second install cannot delete it.
      $out = Invoke-Install $script:v2 '0.2.0'
      (Get-Mcp 'noted_mcp.gone-*.exe').Count | Should Be 0
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 1
      $p.HasExited | Should Be $false
      Get-Returned $out | Should Be $script:stable
    }

    It 'never touches names it does not own' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $foreign = 'aliases.json', 'aliases.json.lock', 'aliases.json.x.tmp', 'noted_mcp.old-notes.txt', 'other.exe'
      $before = @{}
      foreach ($f in $foreign) {
        $p = Join-Path $script:mcp $f
        [IO.File]::WriteAllText($p, "bytes of $f")
        (Get-Item $p).LastWriteTimeUtc = [DateTime]'2020-01-02 03:04:05'
        $before[$f] = "$([IO.File]::ReadAllText($p))|$((Get-Item $p).LastWriteTimeUtc.Ticks)"
      }
      # Leftovers of the installer's own names, which are swept.
      [IO.File]::WriteAllText((Join-Path $script:mcp 'noted_mcp.exe.tmp'), 'x')
      [IO.File]::WriteAllText((Join-Path $script:mcp 'noted_mcp.exe~RF1a2b.TMP'), 'x')
      [IO.File]::WriteAllText((Join-Path $script:mcp "noted_mcp.new-$('a' * 32).exe"), 'x')
      $p = Start-Running $script:stable
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      Hold-File $script:stable 'Read' | Out-Null
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      Release-Held
      Stop-ScratchExe $p
      $script:procs = @()
      Invoke-Install $script:v2 '0.2.0' | Out-Null
      foreach ($f in $foreign) {
        $p = Join-Path $script:mcp $f
        "$([IO.File]::ReadAllText($p))|$((Get-Item $p).LastWriteTimeUtc.Ticks)" | Should Be $before[$f]
      }
      Get-Leftover | Should BeNullOrEmpty
    }

    It 'leaves an up-to-date copy alone even while it runs' {
      Invoke-Install $script:v1 '0.1.0' | Out-Null
      $p = Start-Running $script:stable
      $out = Invoke-Install $script:v1 '0.1.0'
      Get-Said $out | Should Match 'up to date'
      Get-Said $out | Should Not Match 'NOT refreshed'
      (Get-Mcp 'noted_mcp.old-*.exe').Count | Should Be 0
      $p.HasExited | Should Be $false
    }

    It 'refuses a source whose version is not the expected one' {
      $out = Invoke-Install $script:v2 '0.1.0'
      Get-Returned $out | Should BeNullOrEmpty
      Test-Path $script:stable | Should Be $false
    }
  }
}

Describe 'Install-McpServer killed between steps' {
  # The child script is text, written to the scratch folder by BeforeEach.
  $child = @'
param([string]$Guard, [string]$Script, [string]$Source, [string]$Local, [string]$Probe, [string]$Version, [string]$Marker)
$ErrorActionPreference = 'Stop'
. $Guard
Import-ScriptFunction $Script
$global:InstallHook = { param($s) if ($s -eq $env:NOTED_TEST_KILL_AT) { Stop-Process -Id $PID -Force } }
Install-McpServer $Source $Local -ExpectVersion $Version -LockWait 0 -ProbeRoot $Probe -ProbeTimeout 5 | Out-Null
# Only reached when the install was not killed.
Set-Content -LiteralPath $Marker 'returned'
'@

  BeforeEach {
    $ErrorActionPreference = 'Stop'
    Import-ScriptFunction (Join-Path $scripts 'mcp-install.ps1')
    $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $script:local = Join-Path $script:root 'local'
    $script:mcp = Join-Path $script:local 'Noted\mcp'
    $script:stable = Join-Path $script:mcp 'noted_mcp.exe'
    $script:probe = Join-Path $script:root 'probe'
    $script:v1 = Join-Path $script:root 'src\v1\noted_mcp.exe'
    $script:v2 = Join-Path $script:root 'src\v2\noted_mcp.exe'
    New-FakeMcpServer $script:v1 '0.1.0' 'one'
    New-FakeMcpServer $script:v2 '0.2.0' 'two'
    $script:childFile = Join-Path $script:root 'child.ps1'
    Set-Content -LiteralPath $script:childFile $child
  }
  function Get-Served([string]$Exe) {
    $r = Get-McpServerVersion $Exe (Join-Path $script:root ('p' + [guid]::NewGuid().ToString('N'))) 5
    if ($r.Ok) { $r.Version }
  }

  # What each kill leaves (a step's name is the step that had just finished).
  # aside and staged: how many noted_mcp.old-* and noted_mcp.new-* files the
  # kill leaves before the next install.
  foreach ($case in @(
      @{ step = '0'; now = '0.1.0'; aside = 0; staged = 0 }, @{ step = '1'; now = '0.1.0'; aside = 0; staged = 1 },
      @{ step = '2'; now = '0.1.0'; aside = 0; staged = 1 }, @{ step = '3'; now = '0.1.0'; aside = 0; staged = 1 },
      @{ step = '5a'; now = '0.1.0'; aside = 0; staged = 1 }, @{ step = '5a2'; now = '0.1.0'; aside = 0; staged = 1 },
      @{ step = '5b'; now = $null; aside = 1; staged = 1 },
      @{ step = '5c'; now = '0.2.0'; aside = 1; staged = 0 }, @{ step = '5d'; now = '0.2.0'; aside = 1; staged = 0 },
      @{ step = 'sweep'; now = '0.2.0'; aside = 1; staged = 0 },
      @{ step = '6'; now = '0.2.0'; aside = 0; staged = 0 })) {
    It "killed after step $($case.step): complete files only, no lock, and the next install ends clean" {
      Install-McpServer $script:v1 $script:local -ExpectVersion '0.1.0' -ProbeRoot $script:probe 6>$null | Out-Null
      $marker = Join-Path $script:root 'returned.txt'
      $args2 = @('-Guard', (Join-Path $scripts 'test\ScratchGuard.ps1'), '-Script', (Join-Path $scripts 'mcp-install.ps1'), '-Source', $script:v2, '-Local', $script:local, '-Probe', $script:probe, '-Version', '0.2.0', '-Marker', $marker)
      Invoke-ScratchPowerShell $script:childFile $args2 $script:root @{ NOTED_TEST_KILL_AT = $case.step } | Out-Null
      # The install was killed at the step, not run to its end.
      Test-Path $marker | Should Be $false
      @(Get-ChildItem -LiteralPath $script:mcp -Filter 'noted_mcp.old-*.exe').Count | Should Be $case.aside
      @(Get-ChildItem -LiteralPath $script:mcp -Filter 'noted_mcp.new-*.exe').Count | Should Be $case.staged
      Test-Path (Join-Path $script:mcp 'noted_mcp.install.lock') | Should Be $false
      if ($null -eq $case.now) {
        Test-Path $script:stable | Should Be $false
        Get-Served (Get-ChildItem -LiteralPath $script:mcp -Filter 'noted_mcp.old-*.exe')[0].FullName | Should Be '0.1.0'
      } else {
        Get-Served $script:stable | Should Be $case.now
      }
      Install-McpServer $script:v2 $script:local -ExpectVersion '0.2.0' -ProbeRoot $script:probe 6>$null | Out-Null
      (Get-FileHash -LiteralPath $script:stable).Hash | Should Be (Get-FileHash -LiteralPath $script:v2).Hash
      @(Get-ChildItem -LiteralPath $script:mcp -Force | Where-Object { $_.Name -match '^noted_mcp\.(new|old)-|\.tmp$|\.lock$' }).Count | Should Be 0
    }
  }
}

Describe 'Install-McpServer is defined once, in mcp-install.ps1 (R-6)' {
  foreach ($fn in 'Install-McpServer', 'Get-McpServerVersion') {
    It "defines $fn in mcp-install.ps1 and in neither register-mcp.ps1 nor package-windows.ps1" {
      { Get-ScriptFunctionText (Join-Path $scripts 'mcp-install.ps1') $fn } | Should Not Throw
      { Get-ScriptFunctionText (Join-Path $scripts 'register-mcp.ps1') $fn } | Should Throw 'not found'
      { Get-ScriptFunctionText (Join-Path $scripts 'package-windows.ps1') $fn } | Should Throw 'not found'
    }
  }

  It 'both scripts dot-source it from their own folder' {
    foreach ($s in 'register-mcp.ps1', 'package-windows.ps1') {
      (Get-Content -LiteralPath (Join-Path $scripts $s) -Raw) | Should Match "mcp-install\.ps1"
    }
  }

  It 'reads the probe answer with ConvertFrom-Json, which Windows PowerShell and PowerShell 7 both have (R-2)' {
    $t = Get-ScriptFunctionText (Join-Path $scripts 'mcp-install.ps1') 'Get-McpServerVersion'
    $t | Should Match 'ConvertFrom-Json'
    $t | Should Not Match 'JavaScriptSerializer|System\.Web'
  }
}

Describe 'the probe isolates the server from everything real (R-7)' {
  # The fake server fails unless its data dir, alias dir, APPDATA and
  # LOCALAPPDATA all name the one empty folder it was given. Each case removes
  # one of those from a copy of the probe: the probe must then fail.
  $fake = Join-Path $TestDrive 'isolation\noted_mcp.exe'
  New-FakeMcpServer $fake '0.1.0' 'iso'
  $dd = '--data-dir `"$EmptyDir`" '
  $ad = ' --alias-dir `"$EmptyDir`"'
  foreach ($case in @(
      @{ n = 'the data dir'; cut = $dd }, @{ n = 'the alias dir'; cut = $ad },
      @{ n = 'APPDATA'; cut = '$psi.EnvironmentVariables[''APPDATA''] = $EmptyDir' },
      @{ n = 'LOCALAPPDATA'; cut = '$psi.EnvironmentVariables[''LOCALAPPDATA''] = $EmptyDir' })) {
    It "fails when the probe leaves out $($case.n)" {
      $text = Get-ScriptFunctionText (Join-Path $scripts 'mcp-install.ps1') 'Get-McpServerVersion'
      $mut = $text.Replace($case.cut, '').Replace('function Get-McpServerVersion', 'function Get-McpServerVersionCut')
      $mut | Should Not Be ($text.Replace('function Get-McpServerVersion', 'function Get-McpServerVersionCut'))
      $f = Join-Path $TestDrive "cut-$([guid]::NewGuid().ToString('N')).ps1"
      [IO.File]::WriteAllText($f, $mut)
      Import-ScriptFunction $f 'Get-McpServerVersionCut'
      Initialize-Launcher
      (Get-McpServerVersionCut $fake (Join-Path $TestDrive "e$([guid]::NewGuid().ToString('N'))") 3).Ok | Should Be $false
    }
  }
  It 'answers when the probe is whole' {
    Import-ScriptFunction (Join-Path $scripts 'mcp-install.ps1')
    (Get-McpServerVersion $fake (Join-Path $TestDrive "e$([guid]::NewGuid().ToString('N'))") 5).Ok | Should Be $true
  }
}

Describe 'register-mcp.ps1' {
  BeforeEach {
    # A fake repository: <tree>\app and <tree>\packages\noted_mcp, whose
    # pubspec.yaml declares the version a release-build exe must report.
    $script:tree = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $script:app = Join-Path $script:tree 'app'
    New-Item -ItemType Directory -Force (Join-Path $script:app 'scripts') | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $script:tree 'packages\noted_mcp') | Out-Null
    Set-Content (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml') "name: noted_mcp`nversion: 0.3.0"
    $script:reg = Join-Path $script:app 'scripts\register-mcp.ps1'
    Copy-Item (Join-Path $scripts 'register-mcp.ps1') $script:reg
    Copy-Item (Join-Path $scripts 'mcp-install.ps1') (Join-Path $script:app 'scripts')
    $script:release =Join-Path $script:app 'build\windows\x64\runner\Release\noted_mcp.exe'
    $script:held = Join-Path $script:app 'build\noted_mcp.new.exe'
    $script:local = Join-Path $script:app 'local'
  }

  function Run-Register([hashtable]$More = @{}) {
    # No Claude Code and no desktop file (a fake claude is passed anyway).
    $p = @{ SkipCode = $true; SkipDesktop = $true } + (Get-RegisterTargets $script:app)
    foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
    Invoke-RegisterScript $p $script:reg $script:app
  }

  # In place is for a machine with no %LOCALAPPDATA% (0133, 0285), and the exe
  # is still checked (R-4).
  function Run-RegisterInPlace([hashtable]$More = @{}) { Run-Register ($More + @{ NoCopy = $true; LocalAppData = '' }) }

  It 'stops with nothing changed when mcp-install.ps1 is not beside it (R-6)' {
    Remove-Item -LiteralPath (Join-Path $script:app 'scripts\mcp-install.ps1')
    New-FakeMcpServer $script:release '0.3.0' 'x'
    $msg = ''
    try { Run-Register | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'mcp-install\.ps1 is missing'
    $msg | Should Match 'unzip the whole package'
    Test-Path (Join-Path $script:local 'Noted') | Should Be $false
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'warns with -NoCopy that the build-output exe is registered in place, when there is no LOCALAPPDATA' {
    New-FakeMcpServer $script:release '0.3.0' 'x'
    $out = Run-RegisterInPlace
    $out | Should Match '-NoCopy: .* is registered in place'
    $out | Should Match 'blocks rebuilding'
    $out | Should Match 'replace'
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
  }

  It 'registers a checked exe in place with -NoCopy even when there is a LOCALAPPDATA, with the warning, and copies nothing (N1)' {
    New-FakeMcpServer $script:release '0.3.0' 'x'
    $out = Run-Register @{ NoCopy = $true }
    $out | Should Match '-NoCopy: .* is registered in place'
    Get-PrintedCommand $out | Should Be (Resolve-Path $script:release).Path
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
  }

  It 'refuses an unchecked exe with -NoCopy when there is a LOCALAPPDATA: the pubspec version applies to an exe it found (N1, N5)' {
    New-FakeMcpServer $script:release '0.1.0' 'stale'
    $msg = ''
    try { Run-Register @{ NoCopy = $true; SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match '0\.3\.0 is expected'
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'does not register in place an exe that is not the Noted server, or not the version beside it (R-4)' {
    New-Exe $script:release 'a text file'
    $msg = ''
    try { Run-RegisterInPlace @{ SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'did not answer as the Noted server'
    New-FakeMcpServer $script:release '0.3.0' 'x' 'wrongName'
    $msg = ''
    try { Run-RegisterInPlace @{ SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'not as the Noted server'
    New-FakeMcpServer $script:release '0.3.0' 'x'
    [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $script:release) 'noted_mcp.version'), '0.9.0')
    $msg = ''
    try { Run-RegisterInPlace @{ SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match '0\.9\.0 is expected'
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'with -PrintOnly prints the entry, copies nothing and changes nothing' {
    New-Exe $script:release 'exe'
    $out = Run-Register @{ PrintOnly = $true; SkipCode = $false; SkipDesktop = $false }
    Test-Path (Join-Path $script:local 'Noted\mcp') | Should Be $false
    Test-Path (Join-Path $script:app 'roaming') | Should Be $false
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
    $out | Should Not Match 'Copied'
    $out | Should Not Match '-NoCopy'
    $out | Should Match 'paste by hand, use the copy'
    Get-PrintedCommand $out | Should Be (Resolve-Path $script:release).Path
  }

  It 'does not print the -NoCopy warning when it copies' {
    New-FakeMcpServer $script:release '0.3.0' 'release'
    $out = Run-Register
    $out | Should Not Match '-NoCopy'
    $out | Should Match 'Installed MCP server 0\.3'
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    (Get-FileHash $dest).Hash | Should Be (Get-FileHash $script:release).Hash
    Get-PrintedCommand $out | Should Be $dest
  }

  It 'registers the exe beside the script, not a newer fallback' {
    $beside = Join-Path $script:app 'scripts\noted_mcp.exe'
    New-FakeMcpServer $beside '0.3.0' 'beside'
    New-FakeMcpServer $script:held '0.3.0' 'fallback'
    (Get-Item $beside).LastWriteTime = (Get-Date).AddHours(-2)
    (Get-Item $script:held).LastWriteTime = (Get-Date).AddHours(-1)
    $out = Run-RegisterInPlace
    Get-PrintedCommand $out | Should Be $beside
  }

  It 'takes the newer held-fallback exe over the release exe' {
    New-FakeMcpServer $script:release '0.3.0' 'release'
    New-FakeMcpServer $script:held '0.3.0' 'fallback'
    (Get-Item $script:release).LastWriteTime = (Get-Date).AddHours(-2)
    (Get-Item $script:held).LastWriteTime = (Get-Date).AddHours(-1)
    Run-RegisterInPlace | Should Match 'noted_mcp\.new\.exe'
  }

  It 'keeps the release exe when it is newer than the fallback' {
    New-FakeMcpServer $script:release '0.3.0' 'release'
    New-FakeMcpServer $script:held '0.3.0' 'fallback'
    (Get-Item $script:held).LastWriteTime = (Get-Date).AddHours(-2)
    (Get-Item $script:release).LastWriteTime = (Get-Date).AddHours(-1)
    Run-RegisterInPlace | Should Not Match 'noted_mcp\.new\.exe'
  }

  It 'refuses a release-build exe that reports another version than the server pubspec declares, and one with no pubspec to check against (R-2)' {
    New-FakeMcpServer $script:release '0.1.0' 'stale'
    $msg = ''
    try { Run-Register | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'not installed'
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
    Remove-Item -LiteralPath (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml')
    New-FakeMcpServer $script:release '0.3.0' 'fresh'
    $msg = ''
    try { Run-Register | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'no packages.noted_mcp.pubspec.yaml|not installed'
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
  }

  It 'uses the fallback when there is no release exe' {
    New-FakeMcpServer $script:held '0.3.0' 'fallback'
    Run-RegisterInPlace | Should Match 'noted_mcp\.new\.exe'
  }

  It 'replaces the copy a running server holds, and registers the copy path' {
    New-FakeMcpServer $script:release '0.4.0' 'new'
    Set-Content (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml') "name: noted_mcp`nversion: 0.4.0"
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.3.0' 'old'
    $p = Start-ScratchExe $dest
    try { $out = Run-Register } finally { Stop-ScratchExe $p }
    $out | Should Match 'Installed MCP server 0\.4'
    (Get-FileHash $dest).Hash | Should Be (Get-FileHash $script:release).Hash
    Get-PrintedCommand $out | Should Be $dest
  }

  It 'keeps the old copy, and registers nothing, when a process holds it without sharing, so it cannot be checked (R-3)' {
    New-FakeMcpServer $script:release '0.4.0' 'new'
    Set-Content (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml') "name: noted_mcp`nversion: 0.4.0"
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.3.0' 'old'
    $before = (Get-FileHash $dest).Hash
    $h = New-Object IO.FileStream($dest, 'Open', 'Read', ([IO.FileShare]'None'))
    $msg = ''
    try { Run-Register @{ SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message } finally { $h.Dispose() }
    $msg | Should Match 'nothing was registered'
    (Get-FileHash $dest).Hash | Should Be $before
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'puts a copy back and stops, registering nothing, when no exe to install is found' {
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.3.0' 'old'
    $aside = Join-Path $script:local "Noted\mcp\noted_mcp.old-$('b' * 32).exe"
    Move-Item $dest $aside
    $failed = $false; $out = ''
    try { $out = Run-Register } catch { $failed = $true; $out = $_.Exception.Message }
    $failed | Should Be $true
    $out | Should Match 'noted_mcp.exe not found'
    Test-Path $dest | Should Be $true
    Test-Path $aside | Should Be $false
  }

  It 'prints how to put a copy back, and stops, when there is no copy and no exe to install' {
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-Item -ItemType Directory -Force (Split-Path -Parent $dest) | Out-Null
    $aside = Join-Path $script:local "Noted\mcp\noted_mcp.old-$('b' * 32).exe"
    New-Exe $aside 'a text file: it does not answer as the server'
    $all = New-Object Collections.ArrayList
    try { Run-Register | ForEach-Object { [void]$all.Add("$_") } } catch { [void]$all.Add($_.Exception.Message) }
    ($all -join "`n") | Should Match 'noted_mcp.exe not found'
    Test-Path $dest | Should Be $false
    Test-Path $aside | Should Be $true
  }

  It 'refuses an explicit -Exe with -NoCopy that is not the pubspec version, and an empty version file, and a source with no version to check (R-1)' {
    New-FakeMcpServer $script:release '0.1.0' 'stale'
    $msg = ''
    try { Run-Register @{ NoCopy = $true; Exe = $script:release; SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match '0\.3\.0 is expected'
    # An empty version file does not switch the comparison off.
    New-FakeMcpServer $script:release '0.1.0' 'stale'
    [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $script:release) 'noted_mcp.version'), '  ')
    $msg = ''
    try { Run-Register @{ Exe = $script:release; SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'is empty|not installed'
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
    # No version file, no -Expect, no pubspec: nothing to check against.
    Remove-Item -LiteralPath (Join-Path (Split-Path -Parent $script:release) 'noted_mcp.version')
    Remove-Item -LiteralPath (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml')
    $msg = ''
    try { Run-Register @{ Exe = $script:release; SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'nothing to check it against|not installed'
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'registers nothing when the version could not be looked up before the lock and another install holds it (R-1)' {
    New-FakeMcpServer $script:release '0.3.0' 'new'
    Remove-Item -LiteralPath (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml')
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.1.0' 'any version'
    $lock = New-Object IO.FileStream((Join-Path $script:local 'Noted\mcp\noted_mcp.install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $msg = ''
    try { Run-Register @{ SkipCode = $false; InstallLockWait = 0 } | Out-Null } catch { $msg = $_.Exception.Message } finally { $lock.Dispose() }
    $msg | Should Match 'nothing was registered|not installed|nothing to check'
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'keeps an exe registered in place from being replaced while the clients are registered (N2)' {
    New-FakeMcpServer $script:release '0.3.0' 'in place'
    $rival = Join-Path $script:app 'rival\noted_mcp.exe'
    New-FakeMcpServer $rival '0.3.0' 'rival'
    $bin = Join-Path $script:app 'swapbin'
    New-Item -ItemType Directory -Force $bin | Out-Null
    $cmd = Join-Path $bin 'claude.cmd'
    $lines = @('@echo off', 'if "%2"=="remove" (', "  move /y `"$($script:release)`" `"$($script:release).moved`" >nul 2>&1", "  copy /y `"$rival`" `"$($script:release)`" >nul 2>&1", ')', 'echo %CLAUDE_CONFIG_DIR%^|%*>>"%~dp0claude.log"', 'exit /b 0')
    [IO.File]::WriteAllText($cmd, ($lines -join "`r`n") + "`r`n")
    $before = (Get-FileHash -LiteralPath $script:release).Hash
    Run-Register @{ NoCopy = $true; SkipCode = $false; ClaudeCommand = $cmd } | Out-Null
    (Get-FileHash -LiteralPath $script:release).Hash | Should Be $before
    Test-Path "$($script:release).moved" | Should Be $false
  }

  It 'refuses to register an exe in place that another program holds without sharing, saying it could not be held (N2)' {
    New-FakeMcpServer $script:release '0.3.0' 'in place'
    $h = New-Object IO.FileStream($script:release, 'Open', 'Read', ([IO.FileShare]'None'))
    $msg = ''
    try { Run-Register @{ NoCopy = $true; SkipCode = $false } | Out-Null } catch { $msg = $_.Exception.Message } finally { $h.Dispose() }
    $msg | Should Match 'could not be held to check it; nothing was registered'
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  It 'keeps the verified copy from being replaced while the clients are registered (R-2)' {
    New-FakeMcpServer $script:release '0.3.0' 'verified'
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    $rival = Join-Path $script:app 'rival\noted_mcp.exe'
    New-FakeMcpServer $rival '0.3.0' 'rival'
    # A claude whose `mcp remove` tries to replace the installed copy.
    $bin = Join-Path $script:app 'swapbin'
    New-Item -ItemType Directory -Force $bin | Out-Null
    $cmd = Join-Path $bin 'claude.cmd'
    $lines = @('@echo off', 'if "%2"=="remove" (', "  move /y `"$dest`" `"$dest.moved`" >nul 2>&1", "  copy /y `"$rival`" `"$dest`" >nul 2>&1", ')', 'echo %CLAUDE_CONFIG_DIR%^|%*>>"%~dp0claude.log"', 'exit /b 0')
    [IO.File]::WriteAllText($cmd, ($lines -join "`r`n") + "`r`n")
    Run-Register @{ SkipCode = $false; ClaudeCommand = $cmd } | Out-Null
    (Get-FileHash -LiteralPath $dest).Hash | Should Be (Get-FileHash -LiteralPath $script:release).Hash
    Test-Path "$dest.moved" | Should Be $false
    (Get-Content (Join-Path $bin 'claude.log') | Where-Object { $_ -match 'mcp add' }).Count | Should Be 1
  }

  It 'registers nothing when another install holds the lock and the kept copy is not the version the package declares (N2)' {
    New-FakeMcpServer $script:release '0.4.0' 'new'
    Set-Content (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml') "name: noted_mcp`nversion: 0.4.0"
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.3.0' 'old'
    $lock = New-Object IO.FileStream((Join-Path $script:local 'Noted\mcp\noted_mcp.install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $msg = ''
    try { Run-Register @{ SkipCode = $false; InstallLockWait = 0 } | Out-Null } catch { $msg = $_.Exception.Message } finally { $lock.Dispose() }
    $msg | Should Match 'nothing was registered'
    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
  }

  Context 'the finish check (-CheckInstalled)' {
    function Run-Check([hashtable]$More = @{}) {
      $p = @{ CheckInstalled = $true } + (Get-RegisterTargets $script:app)
      foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
      $global:LASTEXITCODE = 0
      $out = (Invoke-ScratchScript $script:reg $p $script:app | Out-String -Width 4000)
      @{ Out = $out; Code = $LASTEXITCODE }
    }
    BeforeEach {
      $script:pkgExe = Join-Path $script:app 'pkg\noted_mcp.exe'
      $script:installed = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
      New-FakeMcpServer $script:pkgExe '0.5.0' 'pkg'
      New-FakeMcpServer $script:installed '0.5.0' 'pkg'
    }

    It 'passes when the installed server answers with the expected version and is the package copy' {
      $r = Run-Check @{ Expect = '0.5.0'; Package = $script:pkgExe }
      $r.Code | Should Be 0
      $r.Out | Should Match 'version 0\.5'
      $r.Out | Should Match 'is current'
    }

    It 'fails when -Package names a file that does not exist (R-6)' {
      $r = Run-Check @{ Expect = '0.5.0'; Package = (Join-Path $script:app 'pkg\gone.exe') }
      $r.Code | Should Be 1
      $r.Out | Should Match 'CHECK FAILED: the package copy named with -Package does not exist'
      $r.Out | Should Not Match 'is current'
    }

    It 'fails on another version' {
      $r = Run-Check @{ Expect = '0.6.0'; Package = $script:pkgExe }
      $r.Code | Should Be 1
      $r.Out | Should Match 'CHECK FAILED: the installed server is version 0\.5\.0, expected 0\.6\.0'
    }

    It 'fails when the installed copy is not the package copy' {
      New-FakeMcpServer $script:installed '0.5.0' 'older build'
      $r = Run-Check @{ Expect = '0.5.0'; Package = $script:pkgExe }
      $r.Code | Should Be 1
      $r.Out | Should Match 'different SHA-256'
    }

    It 'fails when there is no installed server, or it does not answer' {
      Remove-Item $script:installed
      (Run-Check @{ Expect = '0.5.0' }).Code | Should Be 1
      New-Exe $script:installed 'not a program'
      $r = Run-Check @{ Expect = '0.5.0' }
      $r.Code | Should Be 1
      $r.Out | Should Match 'did not answer'
    }

    It 'changes nothing' {
      $before = (Get-FileHash $script:installed).Hash
      Run-Check @{ Expect = '0.5.0'; Package = $script:pkgExe } | Out-Null
      (Get-FileHash $script:installed).Hash | Should Be $before
      @(Get-ChildItem (Split-Path -Parent $script:installed)).Count | Should Be 1
    }
  }
}

Describe 'register-mcp.ps1 writing the Claude desktop configuration' {
  # Every path is under $TestDrive and passed explicitly (Invoke-ScratchScript
  # refuses a run without them and points the environment there too), and
  # `claude` is a fake that logs its calls.
  BeforeEach {
    $script:app = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force (Join-Path $script:app 'scripts') | Out-Null
    $script:reg = Join-Path $script:app 'scripts\register-mcp.ps1'
    Copy-Item (Join-Path $scripts 'register-mcp.ps1') $script:reg
    Copy-Item (Join-Path $scripts 'mcp-install.ps1') (Join-Path $script:app 'scripts')
    $script:lib = Join-Path $script:app 'scripts\mcp-install.ps1'
    $script:roam =Join-Path $script:app 'roaming'
    $script:local = Join-Path $script:app 'local'
    New-Item -ItemType Directory -Force $script:roam, $script:local | Out-Null
    $script:fakeClaude = New-FakeClaude (Join-Path $script:app 'fakebin')
    $script:claudeLog = Join-Path $script:app 'fakebin\claude.log'
    $script:claudeCfg = Join-Path $script:app 'claudecfg'
    # The installed copy's own path: the script installs from it (up to date)
    # and registers it, as it would from the release folder.
    $script:exe = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $script:exe '0.3.0' 'desk'
    $script:pkgDir = Join-Path $script:local 'Packages\Claude_abc123\LocalCache\Roaming\Claude'
    $script:pkgCfg = Join-Path $script:pkgDir 'claude_desktop_config.json'
    $script:realDir = Join-Path $script:roam 'Claude'
    $script:realCfg = Join-Path $script:realDir 'claude_desktop_config.json'
  }
  function Run-Desktop([hashtable]$More = @{}) {
    $p = @{ Exe = $script:exe; Expect = '0.3.0'; NoCopy = $false; SkipCode = $true; AppData = $script:roam; LocalAppData = $script:local; ClaudeCommand = $script:fakeClaude; ClaudeConfigDir = $script:claudeCfg }
    foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
    Invoke-RegisterScript $p $script:reg $script:app
  }
  function Get-DesktopParams {
    @{ Exe = $script:exe; Expect = '0.3.0'; NoCopy = $false; SkipCode = $true; AppData = $script:roam; LocalAppData = $script:local; ClaudeCommand = $script:fakeClaude; ClaudeConfigDir = $script:claudeCfg }
  }
  function Claude-Calls { @(if (Test-Path $script:claudeLog) { Get-Content $script:claudeLog }) }
  function Put([string]$Path, [byte[]]$Bytes) {
    New-Item -ItemType Directory -Force (Split-Path -Parent $Path) | Out-Null
    [IO.File]::WriteAllBytes($Path, $Bytes)
  }
  function Utf8([string]$s) { (New-Object Text.UTF8Encoding($false)).GetBytes($s) }
  function Entry([string]$sep = ' ') { '"noted": { "command": ' + ('"' + $script:exe.Replace('\', '\\') + '"') + ', "args": [] }' }
  function Read-Bytes([string]$Path) { , [IO.File]::ReadAllBytes($Path) }
  function Leftovers([string]$Dir) { @(Get-ChildItem $Dir -Force | Where-Object { $_.Name -ne 'claude_desktop_config.json' }).Count }

  $other = "{`n  `"theme`": `"dark`",`n  `"mcpServers`": {`n    `"other`": { `"command`": `"x`", `"args`": [`"a`"], `"env`": {} }`n  },`n  `"note`": `"caf\u00e9 \u2013 $([char]0x00fc)`",`n  `"n`": 1.50`n}`n"

  It 'adds only the noted entry to the packaged copy, text otherwise as it was' {
    Put $script:pkgCfg (Utf8 $other)
    $out = Run-Desktop
    $expected = $other.Replace("`"env`": {} }`n", "`"env`": {} },`n    $(Entry)`n")
    Read-Text $script:pkgCfg | Should BeExactly $expected
    $out | Should Match 'set mcpServers\.noted in'
    Test-Path $script:realCfg | Should Be $false
    Leftovers $script:pkgDir | Should Be 0
  }

  It 'keeps CRLF line endings' {
    $crlf = $other.Replace("`n", "`r`n")
    Put $script:pkgCfg (Utf8 $crlf)
    Run-Desktop | Out-Null
    $r = Read-Text $script:pkgCfg
    $r | Should Match 'args": \[\] \}\r\n  \}'
    ($r -replace "`r`n", '').Contains("`n") | Should Be $false
  }

  It 'reads a file with a BOM and writes none' {
    $b = [byte[]](0xEF, 0xBB, 0xBF) + (Utf8 $other)
    Put $script:pkgCfg $b
    Run-Desktop | Out-Null
    $r = Read-Bytes $script:pkgCfg
    ($r[0] -eq 0xEF) | Should Be $false
    $r[0] | Should Be ([byte][char]'{')
    Read-Text $script:pkgCfg | Should Match '"noted"'
  }

  It 'replaces an existing noted entry and leaves its neighbours' {
    $old = "{ `"mcpServers`": { `"a`": {`"command`":`"1`"}, `"noted`": { `"command`": `"C:\\old.exe`", `"args`": [`"-x`"] }, `"b`": [] } }"
    Put $script:pkgCfg (Utf8 $old)
    Run-Desktop | Out-Null
    Read-Text $script:pkgCfg | Should BeExactly "{ `"mcpServers`": { `"a`": {`"command`":`"1`"}, $(Entry), `"b`": [] } }"
  }

  It 'adds mcpServers to a file without it, and to an empty object' {
    Put $script:pkgCfg (Utf8 "{`n  `"theme`": `"dark`"`n}`n")
    Run-Desktop | Out-Null
    Read-Text $script:pkgCfg | Should BeExactly "{`n  `"theme`": `"dark`",`n  `"mcpServers`": { $(Entry) }`n}`n"
    Put $script:pkgCfg (Utf8 "{}`n")
    Run-Desktop | Out-Null
    Read-Text $script:pkgCfg | Should BeExactly "{`n  `"mcpServers`": { $(Entry) }`n}`n"
  }

  It 'creates the file, no BOM, when the packaged folder has none' {
    New-Item -ItemType Directory -Force (Join-Path $script:local 'Packages\Claude_abc123') | Out-Null
    Run-Desktop | Out-Null
    $r = Read-Bytes $script:pkgCfg
    $r[0] | Should Be ([byte][char]'{')
    $o = (Read-Text $script:pkgCfg) | ConvertFrom-Json
    $o.mcpServers.noted.command | Should Be $script:exe
  }

  It 'writes the classic %APPDATA%\Claude file when there is no packaged app' {
    Put $script:realCfg (Utf8 $other)
    Run-Desktop | Out-Null
    Read-Text $script:realCfg | Should Match '"noted"'
  }

  It 'prefers the packaged copy and says the other file has a noted entry, leaving it alone' {
    Put $script:pkgCfg (Utf8 $other)
    $stale = '{ "mcpServers": { "noted": { "command": "old" } } }'
    Put $script:realCfg (Utf8 $stale)
    $out = Run-Desktop
    Read-Text $script:realCfg | Should BeExactly $stale
    $out | Should Match "also has a 'noted' entry"
    Read-Text $script:pkgCfg | Should Match '"noted"'
  }

  It 'writes nothing when Claude desktop is not installed, and prints the entry' {
    $out = Run-Desktop
    $out | Should Match 'was not found'
    $out | Should Match '"mcpServers"'
    Test-Path $script:realDir | Should Be $false
  }

  It 'does not call Claude Code with -SkipCode' {
    Put $script:pkgCfg (Utf8 $other)
    Run-Desktop | Out-Null
    (Claude-Calls).Count | Should Be 0
  }

  It 'registers with the Claude Code command and config folder it is given' {
    $oldCfg = $env:CLAUDE_CONFIG_DIR
    Run-Desktop @{ SkipCode = $false; SkipDesktop = $true } | Out-Null
    $calls = Claude-Calls
    $calls.Count | Should Be 2
    $calls[0] | Should Be "$($script:claudeCfg)|mcp remove noted -s user"
    $calls[1] | Should Be "$($script:claudeCfg)|mcp add noted -s user -- $($script:exe)"
    $env:CLAUDE_CONFIG_DIR | Should Be $oldCfg
  }

  It 'refuses an argument it does not know' {
    { Run-Desktop @{ SkipCodee = $true } } | Should Throw
    (Claude-Calls).Count | Should Be 0
  }

  It 'writes nothing with -PrintOnly' {
    Put $script:pkgCfg (Utf8 $other)
    Run-Desktop @{ PrintOnly = $true } | Out-Null
    Read-Text $script:pkgCfg | Should BeExactly $other
  }

  It 'writes the file named by -DesktopConfig' {
    $p = Join-Path $script:app 'elsewhere\c.json'
    Put $p (Utf8 $other)
    Run-Desktop @{ DesktopConfig = $p } | Out-Null
    Read-Text $p | Should Match '"noted"'
  }

  foreach ($case in @(
      @{ n = 'invalid JSON'; t = '{ "a": ' },
      @{ n = 'a top level array'; t = '[1, 2]' },
      @{ n = 'an mcpServers that is not an object'; t = '{ "mcpServers": [] }' },
      @{ n = 'a trailing comma'; t = '{ "a": 1, }' })) {
    It "refuses $($case.n) and leaves the file" {
      Put $script:pkgCfg (Utf8 $case.t)
      $failed = $false
      $out = ''
      try { $out = Run-Desktop } catch { $failed = $true; $out = $_.Exception.Message }
      $failed | Should Be $true
      $out | Should Match 'was not changed'
      Read-Text $script:pkgCfg | Should BeExactly $case.t
      Leftovers $script:pkgDir | Should Be 0
    }
  }

  It 'refuses bytes that are not UTF-8' {
    $b = [byte[]](0x7B, 0x22, 0xE9, 0x22, 0x3A, 0x31, 0x7D)
    Put $script:pkgCfg $b
    { Run-Desktop } | Should Throw
    (Read-Bytes $script:pkgCfg).Length | Should Be $b.Length
  }

  It 'refuses a config another program holds open, and leaves it' {
    Put $script:pkgCfg (Utf8 $other)
    $h = New-Object IO.FileStream($script:pkgCfg, 'Open', 'Read', ([IO.FileShare]'Read'))
    try { { Run-Desktop } | Should Throw } finally { $h.Dispose() }
    Read-Text $script:pkgCfg | Should BeExactly $other
    Leftovers $script:pkgDir | Should Be 0
  }

  It 'refuses when the config changes between reading and replacing it' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    $script:calls = 0
    function Read-ConfigBytes([string]$Path) {
      $script:calls++
      if ($script:calls -eq 2) { [IO.File]::WriteAllText($Path, '{ "theme": "light" }') }
      $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
      try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); , $ms.ToArray() } finally { $fs.Dispose() }
    }
    { Write-DesktopConfig $script:pkgCfg 'noted' $script:exe } | Should Throw 'changed by another program'
    Read-Text $script:pkgCfg | Should BeExactly '{ "theme": "light" }'
    Leftovers $script:pkgDir | Should Be 0
  }

  # A save that lands after the second read, as the config is replaced (R-1).
  # The second Read-ConfigBytes call is the check just before the publish: it
  # captures the bytes, lets a program save, and returns the captured bytes, so
  # the check passes and the publish displaces the save.
  function Get-Displaced { @(Get-ChildItem -LiteralPath $script:pkgDir -Filter '*.displaced' -Force) }

  It 'keeps and merges a save that lands after the second read (11a)' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    $script:calls = 0
    function Read-ConfigBytes([string]$Path) {
      $script:calls++
      $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
      try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); $got = $ms.ToArray() } finally { $fs.Dispose() }
      if ($script:calls -eq 2) { [IO.File]::WriteAllText($Path, '{ "theme": "light" }') }
      , $got
    }
    Write-DesktopConfig $script:pkgCfg 'noted' $script:exe 6>$null
    $o = (Read-Text $script:pkgCfg) | ConvertFrom-Json
    $o.theme | Should Be 'light'
    $o.mcpServers.noted.command | Should Be $script:exe
    $d = Get-Displaced
    $d.Count | Should Be 1
    Read-Text $d[0].FullName | Should BeExactly '{ "theme": "light" }'
    @(Get-ChildItem -LiteralPath $script:pkgDir -Filter '*.tmp' -Force).Count | Should Be 0
  }

  It 'puts the config back when the publish fails after the move (11b)' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    function Publish-ConfigBytes([string]$Tmp, [string]$Path, [string]$Displaced) {
      [IO.File]::Move($Path, $Displaced)
      throw 'ERROR_UNABLE_TO_MOVE_REPLACEMENT_2'
    }
    { Write-DesktopConfig $script:pkgCfg 'noted' $script:exe } | Should Throw 'was not changed'
    Read-Text $script:pkgCfg | Should BeExactly $other
    Leftovers $script:pkgDir | Should Be 0
  }

  It 'keeps both files and names the displaced one when a program re-created the config meanwhile (11c)' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    function Publish-ConfigBytes([string]$Tmp, [string]$Path, [string]$Displaced) {
      [IO.File]::Move($Path, $Displaced)
      [IO.File]::WriteAllText($Path, '{ "theme": "new" }')
      throw 'ERROR_UNABLE_TO_MOVE_REPLACEMENT_2'
    }
    $msg = ''
    try { Write-DesktopConfig $script:pkgCfg 'noted' $script:exe } catch { $msg = $_.Exception.Message }
    $msg | Should Not Match 'was not changed'
    $d = Get-Displaced
    $d.Count | Should Be 1
    $msg.Contains($d[0].FullName) | Should Be $true
    Read-Text $d[0].FullName | Should BeExactly $other
    Read-Text $script:pkgCfg | Should BeExactly '{ "theme": "new" }'
    @(Get-ChildItem -LiteralPath $script:pkgDir -Filter '*.tmp' -Force).Count | Should Be 0
  }

  It 'names the kept displaced file when the merge cannot re-read the config (B2)' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    $script:calls = 0
    function Read-ConfigBytes([string]$Path) {
      $script:calls++
      if ($script:calls -eq 3) { throw 'read blocked' }
      $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
      try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); $got = $ms.ToArray() } finally { $fs.Dispose() }
      if ($script:calls -eq 2) { [IO.File]::WriteAllText($Path, '{ "theme": "light" }') }
      , $got
    }
    $msg = ''
    try { Write-DesktopConfig $script:pkgCfg 'noted' $script:exe 6>$null } catch { $msg = $_.Exception.Message }
    $d = Get-Displaced
    $d.Count | Should Be 1
    $msg | Should Match 'read blocked'
    $msg.Contains($d[0].FullName) | Should Be $true
  }

  It 'reports a displaced file that could not be read as an unresolved conflict, never as safe to delete (R-4)' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    $script:held = $null
    function Publish-ConfigBytes([string]$Tmp, [string]$Path, [string]$Displaced) {
      [IO.File]::Replace($Tmp, $Path, $Displaced)
      $script:held = New-Object IO.FileStream($Displaced, 'Open', 'Read', ([IO.FileShare]'None'))
    }
    $out = ''
    try { $out = (Write-DesktopConfig $script:pkgCfg 'noted' $script:exe 3>&1 6>&1 | Out-String -Width 4000) } finally { $script:held.Dispose() }
    $out | Should Match 'UNRESOLVED CONFLICT'
    $out | Should Not Match 'can be deleted|delete it yourself'
    (Get-Displaced).Count | Should Be 1
  }

  foreach ($case in @(@{ n = 'a text file'; fake = $false }, @{ n = 'a server that answers as another program'; fake = $true })) {
    It "registers nothing, and fails, when $($case.n) is the only exe and there is no copy (B1, R-3)" {
      Put $script:pkgCfg (Utf8 $other)
      Remove-Item -LiteralPath $script:exe -Force
      $exe = Join-Path $script:app 'text\noted_mcp.exe'
      New-Exe $exe 'a text file'
      if ($case.fake) { $exe = Join-Path $script:app 'wrong\noted_mcp.exe'; New-FakeMcpServer $exe '0.9.0' 'x' 'wrongName' }
      $failed = $false; $msg = ''
      try { Run-Desktop @{ NoCopy = $false; SkipCode = $false; Exe = $exe } | Out-Null } catch { $failed = $true; $msg = $_.Exception.Message }
      $failed | Should Be $true
      $msg | Should Match 'nothing was registered'
      (Claude-Calls).Count | Should Be 0
      Read-Text $script:pkgCfg | Should BeExactly $other
      Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
    }
  }

  It 'registers nothing, and fails, when the exe reports another version than noted_mcp.version beside it (R-2)' {
    Remove-Item -LiteralPath $script:exe -Force
    Put $script:pkgCfg (Utf8 $other)
    $dir = Join-Path $script:app 'release'
    New-FakeMcpServer (Join-Path $dir 'noted_mcp.exe') '0.1.0' 'x'
    [IO.File]::WriteAllText((Join-Path $dir 'noted_mcp.version'), "0.7.0`r`n")
    $failed = $false
    try { Run-Desktop @{ NoCopy = $false; SkipCode = $false; Expect = '0.7.0'; Exe = (Join-Path $dir 'noted_mcp.exe') } | Out-Null } catch { $failed = $true }
    $failed | Should Be $true
    (Claude-Calls).Count | Should Be 0
    Read-Text $script:pkgCfg | Should BeExactly $other
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
  }

  It 'installs and registers an exe that reports the version in noted_mcp.version (R-2)' {
    Put $script:pkgCfg (Utf8 $other)
    $dir = Join-Path $script:app 'release'
    New-FakeMcpServer (Join-Path $dir 'noted_mcp.exe') '0.7.0' 'x'
    [IO.File]::WriteAllText((Join-Path $dir 'noted_mcp.version'), '0.7.0')
    Run-Desktop @{ NoCopy = $false; SkipCode = $false; Expect = '0.7.0'; Exe = (Join-Path $dir 'noted_mcp.exe') } | Out-Null
    (Claude-Calls).Count | Should Be 2
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $true
  }

  It 'registers nothing, and fails, when another install holds the lock and there is no installed copy (R-3)' {
    Remove-Item -LiteralPath $script:exe -Force
    Put $script:pkgCfg (Utf8 $other)
    $good = Join-Path $script:app 'good\noted_mcp.exe'
    New-FakeMcpServer $good '0.7.0' 'x'
    $mcp = Join-Path $script:local 'Noted\mcp'
    New-Item -ItemType Directory -Force $mcp | Out-Null
    $lock = New-Object IO.FileStream((Join-Path $mcp 'noted_mcp.install.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $failed = $false; $msg = ''
    try { Run-Desktop @{ NoCopy = $false; SkipCode = $false; Expect = '0.7.0'; Exe = $good; InstallLockWait = 0 } | Out-Null } catch { $failed = $true; $msg = $_.Exception.Message } finally { $lock.Dispose() }
    $failed | Should Be $true
    $msg | Should Match 'nothing was registered'
    (Claude-Calls).Count | Should Be 0
    Read-Text $script:pkgCfg | Should BeExactly $other
  }

  It 'reports a competing change to the noted entry itself as an unresolved conflict, not a merge (R-5)' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Put $script:pkgCfg (Utf8 $other)
    $script:calls = 0
    $theirs = '{ "mcpServers": { "noted": { "command": "C:\\theirs.exe", "args": ["--x"], "env": { "K": "V" } } } }'
    $script:theirs = $theirs
    function Read-ConfigBytes([string]$Path) {
      $script:calls++
      $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
      try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); $got = $ms.ToArray() } finally { $fs.Dispose() }
      if ($script:calls -eq 2) { [IO.File]::WriteAllText($Path, $script:theirs) }
      , $got
    }
    # It must fail (exit 1 from the script), not print success.
    $msg = ''
    try { Write-DesktopConfig $script:pkgCfg 'noted' $script:exe 6>$null } catch { $msg = $_.Exception.Message }
    $msg | Should Match 'UNRESOLVED CONFLICT'
    $msg | Should Not Match 'was merged'
    $d = Get-Displaced
    $d.Count | Should Be 1
    Read-Text $d[0].FullName | Should BeExactly $theirs
    $msg.Contains($d[0].FullName) | Should Be $true
  }

  foreach ($case in @(@{ n = 'a save that is not JSON'; later = $false }, @{ n = 'another save before the merge re-reads the config'; later = $true })) {
    It "stops, keeps the save and names it, for $($case.n) (11d)" {
      Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
      Put $script:pkgCfg (Utf8 $other)
      $script:calls = 0
      $script:later = $case.later
      function Read-ConfigBytes([string]$Path) {
        $script:calls++
        # Call 3 is the merge's re-read of the config.
        if ($script:calls -eq 3 -and $script:later) { [IO.File]::WriteAllText($Path, '{ "theme": "again" }') }
        $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
        try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); $got = $ms.ToArray() } finally { $fs.Dispose() }
        if ($script:calls -eq 2) { [IO.File]::WriteAllText($Path, $(if ($script:later) { '{ "theme": "light" }' } else { 'not json' })) }
        , $got
      }
      $msg = ''
      try { Write-DesktopConfig $script:pkgCfg 'noted' $script:exe 6>$null } catch { $msg = $_.Exception.Message }
      $d = Get-Displaced
      $d.Count | Should Be 1
      $msg.Contains($d[0].FullName) | Should Be $true
      if ($case.later) {
        Read-Text $script:pkgCfg | Should BeExactly '{ "theme": "again" }'
        Read-Text $d[0].FullName | Should BeExactly '{ "theme": "light" }'
      } else {
        Read-Text $d[0].FullName | Should BeExactly 'not json'
        $o = (Read-Text $script:pkgCfg) | ConvertFrom-Json
        $o.theme | Should Be 'dark'
        $o.mcpServers.noted.command | Should Be $script:exe
      }
      @(Get-ChildItem -LiteralPath $script:pkgDir -Filter '*.tmp' -Force).Count | Should Be 0
    }
  }

  foreach ($blank in @('', "  `r`n")) {
    It "stops, and keeps the save, when the competing save is blank ($($blank.Length) bytes) (R-5)" {
      Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
      Put $script:pkgCfg (Utf8 $other)
      $script:calls = 0
      $script:blank = $blank
      function Read-ConfigBytes([string]$Path) {
        $script:calls++
        $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
        try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); $got = $ms.ToArray() } finally { $fs.Dispose() }
        if ($script:calls -eq 2) { [IO.File]::WriteAllText($Path, $script:blank) }
        , $got
      }
      $msg = ''; $out = ''
      try { $out = (Write-DesktopConfig $script:pkgCfg 'noted' $script:exe 6>&1 | Out-String) } catch { $msg = $_.Exception.Message }
      $msg | Should Match 'empty'
      $out | Should Not Match 'was merged'
      $d = Get-Displaced
      $d.Count | Should Be 1
      (Read-Text $d[0].FullName).Length | Should Be $blank.Length
      $o = (Read-Text $script:pkgCfg) | ConvertFrom-Json
      $o.theme | Should Be 'dark'
      $o.mcpServers.noted.command | Should Be $script:exe
    }
  }

  It 'is not a packaged process here' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Test-PackagedProcess | Should Be $false
  }

  It 'reads the packaged-process answer of Windows: 15700 is not packaged, anything else is' {
    Import-ScriptFunction $script:lib; Import-ScriptFunction $script:reg
    Test-PackagedProcess 15700 | Should Be $false
    Test-PackagedProcess 122 | Should Be $true
    Test-PackagedProcess 0 | Should Be $true
  }

  foreach ($case in @(@{ n = 'the packaged copy'; explicit = $false }, @{ n = 'an explicit -DesktopConfig'; explicit = $true })) {
    It "refuses to write $($case.n) from a packaged process, leaves it, and prints the entry" {
      Put $script:pkgCfg (Utf8 $other)
      $more = @{ PackageApiResult = 122 }
      if ($case.explicit) { $more.DesktopConfig = $script:pkgCfg }
      $failed = $false; $out = ''
      try { $out = Run-Desktop $more } catch { $failed = $true; $out = $_.Exception.Message }
      $failed | Should Be $true
      $out | Should Match 'packaged app'
      Read-Text $script:pkgCfg | Should BeExactly $other
      Leftovers $script:pkgDir | Should Be 0
    }
  }

  It 'writes when the packaged-process answer says it is not packaged' {
    Put $script:pkgCfg (Utf8 $other)
    Run-Desktop @{ PackageApiResult = 15700 } | Out-Null
    Read-Text $script:pkgCfg | Should Match '"noted"'
  }

  It 'writes the classic file without a note when the packaged folder has no copy of its own' {
    New-Item -ItemType Directory -Force (Join-Path $script:local 'Packages\Claude_abc123') | Out-Null
    Put $script:realCfg (Utf8 $other)
    $out = Run-Desktop
    Read-Text $script:realCfg | Should Match '"noted"'
    $out | Should Not Match 'also has'
    Test-Path $script:pkgCfg | Should Be $false
  }

  It 'takes the last of duplicate mcpServers and noted keys, as a JSON reader does, and leaves the first alone' {
    $dup = '{ "mcpServers": { "noted": { "command": "first" } }, "mcpServers": { "a": 1, "noted": { "command": "x" }, "noted": { "command": "y" } } }'
    Put $script:pkgCfg (Utf8 $dup)
    Run-Desktop | Out-Null
    Read-Text $script:pkgCfg | Should BeExactly ('{ "mcpServers": { "noted": { "command": "first" } }, "mcpServers": { "a": 1, "noted": { "command": "x" }, ' + (Entry) + ' } }')
  }

  It 'keeps the access rules of the config after the swap' {
    Put $script:pkgCfg (Utf8 $other)
    $acl = Get-Acl -LiteralPath $script:pkgCfg
    $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule('Users', 'ReadAndExecute', 'Allow')))
    Set-Acl -LiteralPath $script:pkgCfg $acl
    $before = (Get-Acl -LiteralPath $script:pkgCfg).GetSecurityDescriptorSddlForm('Access')
    Run-Desktop | Out-Null
    Read-Text $script:pkgCfg | Should Match '"noted"'
    (Get-Acl -LiteralPath $script:pkgCfg).GetSecurityDescriptorSddlForm('Access') | Should Be $before
  }

  # A broken config can hold a secret of another server: nothing of its values
  # may come back in the output or the error.
  $secret = 'sk-QzXq7LmNp2Vb'
  foreach ($case in @(
      @{ n = 'a trailing comma'; t = "{ `"env`": { `"TOKEN`": `"$secret`" }, }" },
      @{ n = 'a bare word as a value'; t = "{ `"env`": { `"TOKEN`": $secret } }" },
      @{ n = 'an mcpServers array'; t = "{ `"mcpServers`": [ `"$secret`" ] }" },
      @{ n = 'a top level array'; t = "[ `"$secret`" ]" },
      @{ n = 'an unterminated string'; t = "{ `"a`": `"$secret" },
      @{ n = 'a missing comma'; t = "{ `"a`": { `"TOKEN`": `"$secret`" } `"b`": 1 }" },
      @{ n = 'an mcpServers string'; t = "{ `"mcpServers`": `"$secret`" }" })) {
    It "does not echo the values of a config with $($case.n)" {
      Put $script:pkgCfg (Utf8 $case.t)
      $all = New-Object Collections.ArrayList
      try { Invoke-ScratchScript $script:reg (Get-DesktopParams) $script:app | ForEach-Object { [void]$all.Add("$_") } }
      catch { [void]$all.Add($_.Exception.Message); [void]$all.Add(($_ | Out-String)); [void]$all.Add(($_.Exception | Out-String)) }
      $text = $all -join "`n"
      $text | Should Match 'was not changed'
      for ($i = 0; $i + 6 -le $secret.Length; $i++) { $text.Contains($secret.Substring($i, 6)) | Should Be $false }
    }
  }
}

Describe 'package-windows.ps1' {
  BeforeEach {
    # A fake repository: <tree>\app (the app) and <tree>\packages\noted_mcp,
    # whose pubspec.yaml declares the version the server must report.
    $script:tree = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $script:app = Join-Path $script:tree 'app'
    $s =Join-Path $script:app 'scripts'
    New-Item -ItemType Directory -Force $s | Out-Null
    Copy-Item (Join-Path $scripts 'package-windows.ps1') $s
    Set-Content (Join-Path $s 'install-shortcuts.ps1') '# fake'
    # The real registration script: the test below runs what the zip carries.
    Copy-Item (Join-Path $scripts 'register-mcp.ps1') $s
    Copy-Item (Join-Path $scripts 'mcp-install.ps1') $s
    Set-Content (Join-Path $script:app 'pubspec.yaml') 'version: 1.2.3'
    New-Item -ItemType Directory -Force (Join-Path $script:tree 'packages\noted_mcp') | Out-Null
    Set-Content (Join-Path $script:tree 'packages\noted_mcp\pubspec.yaml') "name: noted_mcp`nversion: 0.7.0"
    $script:pkg = Join-Path $s 'package-windows.ps1'
    $script:release = Join-Path $script:app 'build\windows\x64\runner\Release'
    New-Exe (Join-Path $script:release 'noted.exe') 'app'
    $script:local = Join-Path $script:app 'local'
    $global:FakeDartArgs = $null
    # What the fake compiler writes: a fake server of this version and payload.
    $global:FakeDartContent = 'compiled'
    $global:FakeDartVersion = '0.7.0'
    function global:git { 'abc1234' }
    # Visible to the script run below (PowerShell scopes are dynamic).
    function global:flutter { throw 'flutter must not run in tests' }
    function global:dart {
      $global:FakeDartArgs = $args
      $out = $args[$args.IndexOf('-o') + 1]
      New-FakeMcpServer $out $global:FakeDartVersion $global:FakeDartContent
      $global:LASTEXITCODE = 0
    }
  }
  function Run-Pkg([hashtable]$More = @{}) {
    Invoke-ScratchScript $script:pkg ($More + @{ LocalAppData = $script:local }) $script:app
  }
  AfterEach {
    # The fakes this Describe defines.
    Remove-Item function:\dart, function:\flutter, function:\git -Force -ErrorAction SilentlyContinue
    Remove-Variable FakeDartArgs, FakeDartContent, FakeDartVersion, GitCalls, FlutterCwd, FakeRepoRoot -Scope Global -ErrorAction SilentlyContinue
  }

  It 'builds the zip and installs the copy, which answers as the server' {
    Run-Pkg @{ SkipBuild = $true } | Out-Null
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    $built = Join-Path $script:app 'build\package\Noted\noted_mcp.exe'
    (Get-FileHash $dest).Hash | Should Be (Get-FileHash $built).Hash
    Import-ScriptFunction (Join-Path $scripts 'mcp-install.ps1')
    $r = Get-McpServerVersion $dest (Join-Path $script:app 'probe') 5
    $r.Ok | Should Be $true
    $r.Version | Should Be '0.7.0'
  }

  It 'replaces the copy a running server holds, and still builds the zip' {
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.6.0' 'old'
    $p = Start-ScratchExe $dest
    try { $out = (Run-Pkg @{ SkipBuild = $true } | Out-String -Width 4000) } finally { Stop-ScratchExe $p }
    $out | Should Match 'Installed MCP server 0\.7\.0'
    (Get-FileHash $dest).Hash | Should Be (Get-FileHash (Join-Path $script:app 'build\package\Noted\noted_mcp.exe')).Hash
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'keeps the old copy, and still builds the zip, when a process holds it without sharing' {
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.6.0' 'old'
    $before = (Get-FileHash $dest).Hash
    $h = New-Object IO.FileStream($dest, 'Open', 'Read', ([IO.FileShare]'None'))
    try { $out = (Run-Pkg @{ SkipBuild = $true } | Out-String -Width 4000) } finally { $h.Dispose() }
    $out | Should Match 'NOT refreshed'
    (Get-FileHash $dest).Hash | Should Be $before
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'keeps the old copy and still builds the zip when the compiled server is not the version the package declares' {
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-FakeMcpServer $dest '0.6.0' 'old'
    $before = (Get-FileHash $dest).Hash
    $global:FakeDartVersion = '0.1.0'
    $out = (Run-Pkg @{ SkipBuild = $true } | Out-String -Width 4000)
    $out | Should Match 'NOT refreshed'
    (Get-FileHash $dest).Hash | Should Be $before
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'packages the expected version, and the bundled register-mcp.ps1 refuses a server that reports another (R-2)' {
    $global:FakeDartVersion = '0.1.0'
    Run-Pkg @{ SkipBuild = $true } | Out-Null
    $stage = Join-Path $script:app 'build\package\Noted'
    (Get-Content -LiteralPath (Join-Path $stage 'noted_mcp.version') -Raw).Trim() | Should Be '0.7.0'
    # The register-mcp.ps1 and noted_mcp.exe that the zip carries, unzipped.
    $unzipped = Join-Path $script:app 'unzipped'
    Expand-Archive -LiteralPath (Join-Path $script:app 'build\Noted-windows-x64.zip') -DestinationPath $unzipped
    $bundled = Join-Path $unzipped 'Noted\register-mcp.ps1'
    Test-Path $bundled | Should Be $true
    (Get-FileHash $bundled).Hash | Should Be (Get-FileHash (Join-Path $scripts 'register-mcp.ps1')).Hash
    (Get-Content -LiteralPath (Join-Path $unzipped 'Noted\noted_mcp.version') -Raw).Trim() | Should Be '0.7.0'
    $t = Get-RegisterTargets $script:app
    $t.LocalAppData = Join-Path $script:app 'local2'
    $cfg = Join-Path $script:app 'desk\claude_desktop_config.json'
    New-Exe $cfg '{ "theme": "dark" }'
    $p = $t + @{ DesktopConfig = $cfg }
    $failed = $false; $said = ''
    try { $said = (Invoke-ScratchScript $bundled $p $script:app | Out-String -Width 4000) } catch { $failed = $true; $said = $_.Exception.Message }
    $failed | Should Be $true

    Test-Path (Join-Path $script:app 'fakebin\claude.log') | Should Be $false
    Read-Text $cfg | Should BeExactly '{ "theme": "dark" }'
    Test-Path (Join-Path $script:app 'local2\Noted\mcp\noted_mcp.exe') | Should Be $false
  }

  It 'installs and registers from the unzipped package when the server is the version it declares (R-6)' {
    Run-Pkg @{ SkipBuild = $true } | Out-Null
    $unzipped = Join-Path $script:app 'unzipped'
    Expand-Archive -LiteralPath (Join-Path $script:app 'build\Noted-windows-x64.zip') -DestinationPath $unzipped
    $bundled = Join-Path $unzipped 'Noted\register-mcp.ps1'
    $t = Get-RegisterTargets $script:app
    $t.LocalAppData = Join-Path $script:app 'local2'
    $cfg = Join-Path $script:app 'desk\claude_desktop_config.json'
    New-Exe $cfg '{ "theme": "dark" }'
    Invoke-ScratchScript $bundled ($t + @{ DesktopConfig = $cfg }) $script:app | Out-Null
    $copy = Join-Path $script:app 'local2\Noted\mcp\noted_mcp.exe'
    (Get-FileHash $copy).Hash | Should Be (Get-FileHash (Join-Path $unzipped 'Noted\noted_mcp.exe')).Hash
    (Read-Text $cfg) | Should Match '"theme": "dark"'
    (Read-Text $cfg).Contains($copy.Replace('\', '\\')) | Should Be $true
  }

  It 'still builds the zip when the copy cannot be made' {
    # LOCALAPPDATA is a file, so the folder cannot be created.
    Set-Content $script:local 'not a folder'
    Run-Pkg @{ SkipBuild = $true } | Out-Null
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'compiles to noted_mcp.new.exe when a process holds the release exe' {
    $rel = Join-Path $script:release 'noted_mcp.exe'
    New-FakeMcpServer $rel '0.7.0' 'running'
    $before = (Get-FileHash $rel).Hash
    $global:FakeDartContent = 'fresh'
    $h = Hold $rel
    try { Run-Pkg @{ SkipBuild = $true } | Out-Null } finally { $h.Dispose() }
    $global:FakeDartArgs[$global:FakeDartArgs.IndexOf('-o') + 1] | Should Be (Join-Path $script:app 'build\noted_mcp.new.exe')
    (Get-FileHash $rel).Hash | Should Be $before
    $packaged = (Get-FileHash (Join-Path $script:app 'build\package\Noted\noted_mcp.exe')).Hash
    $packaged | Should Be (Get-FileHash (Join-Path $script:app 'build\noted_mcp.new.exe')).Hash
    $packaged | Should Not Be $before
    (Get-FileHash (Join-Path $script:local 'Noted\mcp\noted_mcp.exe')).Hash | Should Be $packaged
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  # Fakes for the held-exe path: git adds and removes a worktree folder holding
  # the app folder, and flutter "builds" an exe into the folder it runs in.
  function Set-WorktreeFakes {
    $global:GitCalls = @()
    $global:FlutterCwd = @()
    $global:FakeRepoRoot = (Split-Path -Parent $script:app).Replace('\', '/')
    $global:FakeAppName = Split-Path -Leaf $script:app
    function global:git {
      $global:GitCalls += , ($args -join ' ')
      $global:LASTEXITCODE = 0
      if ($args -contains '--show-toplevel') { return $global:FakeRepoRoot }
      if ($args -contains '--short') { return 'abc1234' }
      if ($args[2] -eq 'status') { return $null }
      if ($args[2] -eq 'worktree' -and $args[3] -eq 'add') {
        New-Item -ItemType Directory -Force (Join-Path $args[5] $global:FakeAppName) | Out-Null
        Set-Content (Join-Path $args[5] "$global:FakeAppName\pubspec.yaml") 'version: 9.9.9'
        New-Item -ItemType Directory -Force (Join-Path $args[5] 'packages\noted_mcp') | Out-Null
        # Not the version of the main tree: the expectation must come from here.
        Set-Content (Join-Path $args[5] 'packages\noted_mcp\pubspec.yaml') 'version: 0.8.0'
        return
      }
      if ($args[2] -eq 'worktree' -and $args[3] -eq 'remove') { Remove-Item -Recurse -Force $args[5]; return }
    }
    function global:flutter {
      $global:FlutterCwd += (Get-Location).Path
      $exe = Join-Path (Get-Location).Path 'build\windows\x64\runner\Release\noted.exe'
      New-Item -ItemType Directory -Force (Split-Path -Parent $exe) | Out-Null
      [IO.File]::WriteAllText($exe, 'new build')
      $global:LASTEXITCODE = 0
    }
  }

  It 'builds in a temporary worktree when a process holds the release exe, and leaves the held exe alone' {
    Set-WorktreeFakes
    # The worktree's package declares 0.8.0, the main tree's 0.7.0: the server
    # compiled in the worktree must be checked against the worktree's.
    $global:FakeDartVersion = '0.8.0'
    $exe = Join-Path $script:release 'noted.exe'
    $h = Hold $exe
    try { Run-Pkg | Out-Null } finally { $h.Dispose() }
    Import-ScriptFunction (Join-Path $scripts 'mcp-install.ps1')
    (Get-McpServerVersion (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') (Join-Path $script:app 'probe') 5).Version | Should Be '0.8.0'
    $adds = @($global:GitCalls | Where-Object { $_ -match ' worktree add --detach ' })
    $adds.Count | Should Be 1
    @($global:GitCalls | Where-Object { $_ -match ' worktree remove --force ' }).Count | Should Be 1
    $global:FlutterCwd.Count | Should Be 1
    $global:FlutterCwd[0].StartsWith($script:app) | Should Be $false
    $tree = ($adds[0] -split ' ')[5]
    Test-Path $tree | Should Be $false
    # The MCP server was compiled from the worktree, before it was removed.
    $global:FakeDartArgs[2].StartsWith($tree) | Should Be $true
    Read-Text $exe | Should Be 'app'
    Read-Text (Join-Path $script:app 'build\package\Noted\noted.exe') | Should Be 'new build'
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'builds in place when nothing holds the release exe' {
    Set-WorktreeFakes
    Run-Pkg | Out-Null
    @($global:GitCalls | Where-Object { $_ -match ' worktree ' }).Count | Should Be 0
    $global:FlutterCwd[0] | Should Be $script:app
    Read-Text (Join-Path $script:app 'build\package\Noted\noted.exe') | Should Be 'new build'
  }
}

Describe 'the scratch guard' {
  $testDir = Join-Path $scripts 'test'

  function Get-Launches([string]$Code) {
    $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
    [IO.File]::WriteAllText($p, $Code)
    @(Get-UnsafeLaunches $p)
  }

  It 'finds no suite that starts a script or runs script text outside the helpers' {
    $files = @(Get-ChildItem $testDir -Filter '*.tests.ps1')
    $files.Count | Should BeGreaterThan 2
    foreach ($f in $files) { @(Get-UnsafeLaunches $f.FullName) -join '; ' | Should BeNullOrEmpty }
  }

  foreach ($case in @(
      @{ n = '& on a Join-Path'; c = '& (Join-Path $root ''register-mcp.ps1'') -PrintOnly' },
      @{ n = '& on an interpolated string'; c = '& "$root\register-mcp.ps1" -PrintOnly' },
      @{ n = '& on a quoted path'; c = '& ''.\register-mcp.ps1'' -PrintOnly' },
      @{ n = '& on a variable copied from another'; c = '$t = $script:reg; & $t -PrintOnly' },
      @{ n = '& on the script variable'; c = '& $script:reg -PrintOnly' },
      @{ n = '& on the package script variable'; c = '& $script:pkg -SkipBuild *>&1' },
      @{ n = '& on powershell held in a variable'; c = '& $ps -NoProfile -File $x' },
      @{ n = '& on a script block'; c = '& { & $x }' },
      @{ n = 'a call by relative path'; c = '.\register-mcp.ps1 -PrintOnly' },
      @{ n = 'a bare script name'; c = 'register-mcp.ps1 -PrintOnly' },
      @{ n = 'powershell -File'; c = 'powershell -File x.ps1' },
      @{ n = 'pwsh'; c = 'pwsh -File x.ps1' },
      @{ n = 'Start-Process'; c = 'Start-Process notepad' },
      @{ n = 'saps'; c = 'saps powershell' },
      @{ n = 'Start-Job -FilePath'; c = 'Start-Job -FilePath $x' },
      @{ n = 'Start-ThreadJob'; c = 'Start-ThreadJob { 1 }' },
      @{ n = 'Invoke-Command'; c = 'Invoke-Command -FilePath $x' },
      @{ n = 'Invoke-Expression'; c = 'Invoke-Expression $text' },
      @{ n = 'iex'; c = '$text | iex' },
      @{ n = '[Diagnostics.Process]::Start'; c = '[Diagnostics.Process]::Start($x)' },
      @{ n = '[System.Diagnostics.Process]::Start'; c = '[System.Diagnostics.Process]::Start($x)' },
      @{ n = 'ProcessStartInfo'; c = '$i = New-Object System.Diagnostics.ProcessStartInfo' },
      @{ n = 'InvokeScript'; c = '$ExecutionContext.InvokeCommand.InvokeScript($x)' },
      @{ n = 'NewScriptBlock'; c = '$ExecutionContext.InvokeCommand.NewScriptBlock($x)' },
      @{ n = '[scriptblock]::Create dot-sourced'; c = '. ([scriptblock]::Create((Get-Content $reg -Raw)))' },
      @{ n = '[scriptblock]::Create'; c = '$sb = [scriptblock]::Create($text)' },
      @{ n = 'a script block Invoke()'; c = '$sb.Invoke()' },
      @{ n = '[PowerShell]::Create'; c = '[PowerShell]::Create().AddScript($x)' },
      @{ n = 'a bare [PowerShell]::Create()'; c = '$ps = [PowerShell]::Create()' },
      @{ n = 'Add-Type'; c = 'Add-Type -TypeDefinition $src' },
      @{ n = 'a COM object'; c = '$s = New-Object -ComObject WScript.Shell' },
      @{ n = 'a dot-source of a variable'; c = '. $path' },
      @{ n = 'a bare claude mcp add'; c = 'claude mcp add other -s user -- C:\x.exe' },
      @{ n = 'a bare claude mcp remove'; c = 'claude mcp remove noted -s user' },
      @{ n = 'claude in a script block'; c = '1 | ForEach-Object { claude mcp list }' },
      @{ n = 'claude in a nested script block'; c = 'It ''x'' { & { claude mcp list } }' },
      @{ n = 'claude.cmd'; c = 'claude.cmd mcp list' },
      @{ n = 'claude.exe'; c = 'claude.exe mcp list' },
      @{ n = 'npx'; c = 'npx @anthropic-ai/claude-code mcp list' },
      @{ n = 'node'; c = 'node cli.js mcp list' },
      @{ n = 'reg add'; c = 'reg add HKCU\Software\Classes\x /ve /d y' },
      @{ n = 'reg.exe'; c = 'reg.exe delete HKCU\Software\Classes\x /f' },
      @{ n = 'setx'; c = 'setx CLAUDE_CONFIG_DIR C:\x' },
      @{ n = 'a call of Get-DesktopConfigTarget with the real environment'; c = 'Get-DesktopConfigTarget $env:APPDATA' },
      @{ n = 'a full call of Get-DesktopConfigTarget with the real environment'; c = 'Get-DesktopConfigTarget $env:APPDATA $env:LOCALAPPDATA ''''' },
      @{ n = 'Install-McpServer -Source only'; c = 'Install-McpServer -Source $src' },
      @{ n = 'Install-McpServer with no root'; c = 'Install-McpServer $src' },
      @{ n = 'Install-McpServer given the real LOCALAPPDATA'; c = 'Install-McpServer $src $env:LOCALAPPDATA' },
      @{ n = 'Install-McpServer given the real LOCALAPPDATA by name'; c = 'Install-McpServer -Source $src -Root $env:LOCALAPPDATA' },
      @{ n = 'Get-McpServerVersion with no empty folder'; c = 'Get-McpServerVersion $exe' },
      @{ n = 'Get-McpServerVersion given the real LOCALAPPDATA as its folder'; c = 'Get-McpServerVersion $exe $env:LOCALAPPDATA' },
      @{ n = 'Publish-ConfigBytes without its displaced name'; c = 'Publish-ConfigBytes $t $p' },
      @{ n = 'Write-DesktopConfig by path only'; c = 'Write-DesktopConfig -Path $p' },
      @{ n = 'a splatted Install-McpServer'; c = 'Install-McpServer @args' },
      @{ n = 'a file that does not parse'; c = 'Install-McpServer $src (' })) {
    It "flags $($case.n)" {
      @(Get-Launches $case.c).Count | Should BeGreaterThan 0
    }
  }

  foreach ($case in @(
      @{ n = 'Invoke-ScratchScript'; c = 'Invoke-ScratchScript $script:reg @{} $x' },
      @{ n = 'Invoke-ScratchPowerShell'; c = 'Invoke-ScratchPowerShell $s @() $x' },
      @{ n = 'Import-ScriptFunction'; c = 'Import-ScriptFunction $script:reg ''Install-McpServer''' },
      @{ n = 'Install-McpServer with a root'; c = 'Install-McpServer $src $root' },
      @{ n = 'Install-McpServer by name, in any order'; c = 'Install-McpServer -Root $r -Source $s' },
      @{ n = 'Install-McpServer with a named and a positional argument, and options'; c = 'Install-McpServer $s -Root $r -ExpectVersion 1 -ProbeRoot $p' },
      @{ n = 'Get-McpServerVersion with both targets'; c = 'Get-McpServerVersion $exe $dir 5' },
      @{ n = 'Publish-ConfigBytes with all three'; c = 'Publish-ConfigBytes -Tmp $t -Path $p -Displaced $d' },
      @{ n = 'Get-DesktopConfigTarget with every argument'; c = 'Get-DesktopConfigTarget $a $l ''''' },
      @{ n = 'Write-DesktopConfig by name'; c = 'Write-DesktopConfig -Path $p -Name noted -Exe $e' },
      @{ n = 'a plain function dot-sourced'; c = '. Get-Fn ''X''' },
      @{ n = 'the guard dot-sourced'; c = '. (Join-Path $PSScriptRoot ''ScratchGuard.ps1'')' })) {
    It "accepts $($case.n)" {
      @(Get-Launches $case.c) -join '; ' | Should BeNullOrEmpty
    }
  }

  It 'loads the functions of a script and nothing else' {
    $marker = Join-Path $TestDrive 'ran.txt'
    $f = Join-Path $TestDrive 'fake.ps1'
    Set-Content $f ("param([string]`$X)`nSet-Content '$marker' 'ran'`nfunction Get-Noted-Probe([string]`$a) { `"probe `$a`" }`nif (`$true) { Set-Content '$marker' 'again' }")
    Import-ScriptFunction $f
    Get-Noted-Probe 'x' | Should Be 'probe x'
    Test-Path $marker | Should Be $false
    { Import-ScriptFunction $f 'Not-There' } | Should Throw 'not found'
    Remove-ImportedScriptFunction 'Get-Noted-Probe'
    Get-Command Get-Noted-Probe -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    $global:NotedImported -contains 'Get-Noted-Probe' | Should Be $false
  }

  It 'refuses a run that forgets a target parameter' {
    $s = Join-Path $TestDrive 'register-mcp.ps1'
    Set-Content $s '# fake'
    $p = @{ AppData = (Join-Path $TestDrive 'a'); LocalAppData = (Join-Path $TestDrive 'l'); ClaudeCommand = (Join-Path $TestDrive 'c.cmd') }
    { Invoke-ScratchScript $s $p $TestDrive } | Should Throw '-ClaudeConfigDir was not passed'
  }

  It 'refuses a path outside the temp folder, or on a real target, and a script it does not know' {
    $s = Join-Path $TestDrive 'package-windows.ps1'
    Set-Content $s '# fake'
    { Invoke-ScratchScript $s @{ LocalAppData = 'C:\Windows' } $TestDrive } | Should Throw 'outside the temp folder'
    $real = Join-Path $global:NotedRealEnv.LocalAppData 'Noted\mcp'
    { Invoke-ScratchScript $s @{ LocalAppData = $real } $TestDrive } | Should Throw 'scratch guard'
    { Assert-ScratchPath (Join-Path $global:NotedRealEnv.UserProfile '.claude.json') 'x' } | Should Throw 'scratch guard'
    $other = Join-Path $TestDrive 'other.ps1'
    Set-Content $other '# fake'
    { Invoke-ScratchScript $other @{} $TestDrive } | Should Throw 'not a known script'
  }

  It 'refuses the real Start menu and Desktop, a registry key that is not a scratch one, and -ResetIconCache' {
    $s = Join-Path $TestDrive 'install-shortcuts.ps1'
    Set-Content $s '# fake'
    $ok = @{ LocalAppData = (Join-Path $TestDrive 'l'); StartMenu = (Join-Path $TestDrive 's'); Desktop = (Join-Path $TestDrive 'd'); RegistryRoot = 'HKCU:\Software\Noted-Test-0123456789abcdef0123456789abcdef\Classes' }
    function With([string]$k, $v) { $h = $ok.Clone(); $h[$k] = $v; $h }
    { Invoke-ScratchScript $s (With StartMenu $global:NotedRealEnv.StartMenu) $TestDrive } | Should Throw 'scratch guard'
    { Invoke-ScratchScript $s (With Desktop $global:NotedRealEnv.Desktop) $TestDrive } | Should Throw 'scratch guard'
    { Invoke-ScratchScript $s (With RegistryRoot 'HKCU:\Software\Classes') $TestDrive } | Should Throw 'registry key'
    { Invoke-ScratchScript $s (With ResetIconCache $true) $TestDrive } | Should Throw 'never passed'
    { Invoke-ScratchScript $s (With ResetIcon $true) $TestDrive } | Should Throw 'never passed'
    $missing = $ok.Clone(); $missing.Remove('RegistryRoot')
    { Invoke-ScratchScript $s $missing $TestDrive } | Should Throw '-RegistryRoot was not passed'
  }

  It 'refuses a -Extra environment variable that is not scratch' {
    $s = Join-Path $TestDrive 'run.ps1'
    Set-Content $s '# fake'
    foreach ($k in 'APPDATA', 'LOCALAPPDATA', 'USERPROFILE', 'CLAUDE_CONFIG_DIR') {
      { Invoke-ScratchPowerShell $s @() $TestDrive @{ $k = 'C:\Windows' } } | Should Throw 'outside the temp folder'
    }
  }

  It 'points APPDATA, LOCALAPPDATA, USERPROFILE and CLAUDE_CONFIG_DIR at scratch for the run, and restores them' {
    $probe = Join-Path $TestDrive 'probe.ps1'
    Set-Content $probe '"$env:APPDATA|$env:LOCALAPPDATA|$env:USERPROFILE|$env:CLAUDE_CONFIG_DIR"; Set-Content (Join-Path $env:USERPROFILE ".claude.json") "x"'
    $before = @($env:APPDATA, $env:LOCALAPPDATA, $env:USERPROFILE, $env:CLAUDE_CONFIG_DIR)
    $snap = Get-RealTargetSnapshot
    $seen = @(Invoke-ScratchScript $probe @{} $TestDrive -Targets @())
    foreach ($v in ($seen[0] -split '\|')) { Assert-ScratchPath $v 'seen' }
    Test-Path (Join-Path ($seen[0] -split '\|')[2] '.claude.json') | Should Be $true
    @($env:APPDATA, $env:LOCALAPPDATA, $env:USERPROFILE, $env:CLAUDE_CONFIG_DIR) -join '|' | Should Be ($before -join '|')
    Assert-RealTargetsUntouched $snap
  }

  It 'restores the environment when the setup fails partway' {
    $scratch = Join-Path $TestDrive 'broken'
    New-Item -ItemType Directory -Force $scratch | Out-Null
    Mock New-Item { throw 'cannot make the folder' } -ParameterFilter { "$Path" -like '*ClaudeConfig' }
    $before = @($env:APPDATA, $env:LOCALAPPDATA, $env:USERPROFILE, $env:CLAUDE_CONFIG_DIR) -join '|'
    $probe = Join-Path $TestDrive 'probe2.ps1'
    Set-Content $probe '# fake'
    { Invoke-ScratchScript $probe @{} $scratch -Targets @() } | Should Throw
    @($env:APPDATA, $env:LOCALAPPDATA, $env:USERPROFILE, $env:CLAUDE_CONFIG_DIR) -join '|' | Should Be $before
  }

  It 'takes the temp folder once, at load' {
    $global:NotedRealEnv.TempPath | Should Be ([IO.Path]::GetTempPath())
  }

  Context 'the snapshot of the real targets' {
    # A copy of the real environment record, pointed at scratch folders, so
    # each kind of change can be made and seen without touching a real file.
    function Enter-FakeReal {
      $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
      $regBase = 'Software\Noted-Test-' + [guid]::NewGuid().ToString('N')
      $real = $global:NotedRealEnv
      $fake = @{
        AppData = Join-Path $root 'AppData'; LocalAppData = Join-Path $root 'Local'; UserProfile = Join-Path $root 'User'
        ClaudeConfigDir = $null; TempPath = $real.TempPath; StartMenu = Join-Path $root 'Start'; Desktop = Join-Path $root 'Desk'
        ProjectRoot = Join-Path $root 'Proj'; WorkDir = Join-Path $root 'Work'; RegistryBase = "$regBase\Classes"; RegistryEnvKey = "$regBase\Environment"
      }
      foreach ($d in $fake.AppData, $fake.LocalAppData, $fake.UserProfile, $fake.StartMenu, $fake.Desktop, $fake.ProjectRoot, $fake.WorkDir) { New-Item -ItemType Directory -Force $d | Out-Null }
      $global:NotedRealEnv = $fake
      @{ Real = $real; Fake = $fake; RegBase = $regBase }
    }
    function Exit-FakeReal($State) {
      $global:NotedRealEnv = $State.Real
      [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($State.RegBase, $false)
    }
    function Test-Changed($Snap) {
      try { Assert-RealTargetsUntouched $Snap; $false } catch { $true }
    }

    It 'covers the project .mcp.json, the Desktop and Start menu shortcuts, and everything under Noted\mcp' {
      $st = Enter-FakeReal; $f = $st.Fake
      try {
        $s = Get-RealTargetSnapshot; Set-Content (Join-Path $f.ProjectRoot '.mcp.json') 'x'; Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot; Set-Content (Join-Path $f.WorkDir '.mcp.json') 'x'; Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot; Set-Content (Join-Path $f.Desktop 'Noted.lnk') 'x'; Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot; Set-Content (Join-Path $f.StartMenu 'Noted.lnk') 'x'; Test-Changed $s | Should Be $true
        $mcp = Join-Path $f.LocalAppData 'Noted\mcp'
        New-Item -ItemType Directory -Force $mcp | Out-Null
        $s = Get-RealTargetSnapshot; Set-Content (Join-Path $mcp 'anything.json') 'x'; Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot; Set-Content (Join-Path $mcp 'anything.json') 'longer'; Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot; New-Item -ItemType File -Force (Join-Path $f.AppData 'Claude\claude_desktop_config.json') -Value 'x' | Out-Null; Test-Changed $s | Should Be $true
      } finally { Exit-FakeReal $st }
    }

    It 'covers the Noted keys in the registry: a new key, a value name and a changed value' {
      $st = Enter-FakeReal; $base = $st.Fake.RegistryBase
      try {
        $s = Get-RealTargetSnapshot; [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$base\Noted.Page").Close(); Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot
        $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$base\Noted.Page", $true); $k.SetValue('n', 'a'); $k.Close()
        Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot
        Start-Sleep -Milliseconds 30
        $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$base\Noted.Page", $true); $k.SetValue('n', 'b'); $k.Close()
        Test-Changed $s | Should Be $true
      } finally { Exit-FakeReal $st }
    }

    It 'watches HKCU\Environment (setx): a new value name and the last write time' {
      $st = Enter-FakeReal; $envKey = $st.Fake.RegistryEnvKey
      try {
        $s = Get-RealTargetSnapshot; [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($envKey).Close(); Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot
        $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($envKey, $true); $k.SetValue('NOTED_X', 'a'); $k.Close()
        Test-Changed $s | Should Be $true
        $s = Get-RealTargetSnapshot
        Start-Sleep -Milliseconds 30
        $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($envKey, $true); $k.SetValue('NOTED_X', 'b'); $k.Close()
        Test-Changed $s | Should Be $true
      } finally { Exit-FakeReal $st }
    }

    $claudeBase = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "other": 1, "projects": { "C:\\proj": { "mcpServers": { }, "history": [1] } } }'
    foreach ($case in @(
        @{ n = 'size, time and other keys, which Claude Code rewrites all the time'; changed = $false; j = '{ "other": 2, "more": [1, 2, 3], "projects": { "C:\\proj": { "mcpServers": { }, "history": [1, 2] } }, "mcpServers": { "noted": { "args": [], "command": "C:\\a.exe" } } }' },
        @{ n = 'another user-scope server'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] }, "other": { "command": "C:\\x.exe" } }, "projects": { "C:\\proj": { "mcpServers": { } } } }' },
        @{ n = 'args on noted'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": ["--x"] } }, "projects": { "C:\\proj": { "mcpServers": { } } } }' },
        @{ n = 'env on noted'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [], "env": { "A": "1" } } }, "projects": { "C:\\proj": { "mcpServers": { } } } }' },
        @{ n = 'the command of noted'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\b.exe", "args": [] } }, "projects": { "C:\\proj": { "mcpServers": { } } } }' },
        @{ n = 'a local-scope noted entry in a project, pointing at an exe that is gone'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "projects": { "C:\\proj": { "mcpServers": { "noted": { "command": "C:\\gone\\noted_mcp.exe" } } } } }' },
        @{ n = 'a server in a project not seen before'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "projects": { "C:\\proj": { "mcpServers": { } }, "C:\\new": { "mcpServers": { "x": { } } } } }' },
        @{ n = 'a new project with empty mcpServers, as a session in a new worktree adds'; changed = $false; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "projects": { "C:\\proj": { "mcpServers": { }, "history": [1] }, "C:\\wt": { "mcpServers": { }, "allowedTools": [] } } }' },
        @{ n = 'a new project with no mcpServers'; changed = $false; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "projects": { "C:\\proj": { "mcpServers": { } }, "C:\\wt": { "history": [] } } }' },
        @{ n = 'a removed project whose mcpServers was empty'; changed = $false; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "projects": { } }' },
        @{ n = 'a server in a new project beside an empty one'; changed = $true; j = '{ "mcpServers": { "noted": { "command": "C:\\a.exe", "args": [] } }, "projects": { "C:\\proj": { "mcpServers": { } }, "C:\\wt": { "mcpServers": { "noted": { "command": "C:\\gone.exe" } } } } }' },
        @{ n = 'an emptied config'; changed = $true; j = '{ }' })) {
      It "$(if ($case.changed) { 'sees' } else { 'ignores' }) $($case.n) in the Claude Code config" {
        $st = Enter-FakeReal; $f = $st.Fake
        try {
          $cfg = Join-Path $f.UserProfile '.claude.json'
          Set-Content $cfg $claudeBase
          $s = Get-RealTargetSnapshot
          Set-Content $cfg $case.j
          Test-Changed $s | Should Be $case.changed
        } finally { Exit-FakeReal $st }
      }
    }

    It 'sees a change in a Claude Code config it cannot parse, by its size and time' {
      $st = Enter-FakeReal; $f = $st.Fake
      try {
        $cfg = Join-Path $f.UserProfile '.claude.json'
        Set-Content $cfg ('// a comment the parser rejects' + "`n" + $claudeBase)
        $s = Get-RealTargetSnapshot
        Start-Sleep -Milliseconds 30
        Set-Content $cfg ('// a comment the parser rejects' + "`n" + $claudeBase.Replace('C:\\a.exe', 'C:\\b.exe'))
        Test-Changed $s | Should Be $true
      } finally { Exit-FakeReal $st }
    }
    It 'sees the Claude Code config removed' {
      $st = Enter-FakeReal; $f = $st.Fake
      try {
        $cfg = Join-Path $f.UserProfile '.claude.json'
        Set-Content $cfg $claudeBase
        $s = Get-RealTargetSnapshot
        Remove-Item $cfg
        Test-Changed $s | Should Be $true
      } finally { Exit-FakeReal $st }
    }
    It 'sees the same changes in the config under CLAUDE_CONFIG_DIR' {
      $st = Enter-FakeReal; $f = $st.Fake
      try {
        $f.ClaudeConfigDir = Join-Path $f.UserProfile 'cfg'
        New-Item -ItemType Directory -Force $f.ClaudeConfigDir | Out-Null
        $cfg = Join-Path $f.ClaudeConfigDir '.claude.json'
        Set-Content $cfg '{ "mcpServers": { } }'
        $s = Get-RealTargetSnapshot
        Set-Content $cfg '{ "mcpServers": { "a": { } } }'
        Test-Changed $s | Should Be $true
      } finally { Exit-FakeReal $st }
    }
  }
  It 'fails when a real target changes' {
    $snap = Get-RealTargetSnapshot
    $snap[@($snap.Keys)[0]] = 'tampered'
    { Assert-RealTargetsUntouched $snap } | Should Throw 'a real target changed'
  }
}

Describe 'the real targets' {
  It 'were not touched by this suite' {
    Assert-RealTargetsUntouched $script:realBefore
  }
}

Describe 'a file that is not a program image is never started' {
  # Nothing here starts a bad file: the check is asked, or the launcher is
  # replaced by a stub that records what it was handed. Planted files are
  # kept as images with one header field wrong, or as text, and are only read.
  BeforeEach {
    $ErrorActionPreference = 'Stop'
    Import-ScriptFunction (Join-Path $scripts 'mcp-install.ps1')
    $script:dir =Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $script:good = Join-Path $script:dir 'good\noted_mcp.exe'
    New-FakeMcpServer $script:good '0.1' 'guard'
  }
  AfterEach {
    Remove-Item -LiteralPath 'function:\Start-CheckedProcess' -Force -ErrorAction SilentlyContinue
    Remove-Variable StubStarts -Scope Global -ErrorAction SilentlyContinue
    Initialize-Launcher
  }

  # A copy of the good fake with bytes changed at $Offset (from the start of
  # the file, or from the PE header when $FromPe).
  function New-Patched([byte[]]$Bytes, [int]$Offset, [switch]$FromPe) {
    $copy = Join-Path $script:dir ([guid]::NewGuid().ToString('N') + '\noted_mcp.exe')
    New-Item -ItemType Directory -Force (Split-Path -Parent $copy) | Out-Null
    $all = [IO.File]::ReadAllBytes($script:good)
    if ($FromPe) { $Offset += [BitConverter]::ToInt32($all, 0x3C) }
    for ($i = 0; $i -lt $Bytes.Length; $i++) { $all[$Offset + $i] = $Bytes[$i] }
    [IO.File]::WriteAllBytes($copy, $all)
    $copy
  }
  function New-Planted([byte[]]$Bytes) {
    $copy = Join-Path $script:dir ([guid]::NewGuid().ToString('N') + '\noted_mcp.exe')
    New-Item -ItemType Directory -Force (Split-Path -Parent $copy) | Out-Null
    [IO.File]::WriteAllBytes($copy, $Bytes)
    $copy
  }
  function Get-OsIsArm64 { ([string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture) -eq 'Arm64' }

  It 'accepts a real fake server (the control for every refusal below)' {
    $r = Test-RunnableImage $script:good
    $r.Ok | Should Be $true
  }

  foreach ($case in @(
      @{ n = 'a text file'; error = 'no MZ header'; bytes = [Text.Encoding]::ASCII.GetBytes('competing bytes, long enough to pass the length check, so it is the header that is refused') },
      @{ n = 'a one-byte file'; error = 'too short'; bytes = [byte[]](0x78) },
      @{ n = 'an empty file'; error = 'too short'; bytes = [byte[]]@() },
      @{ n = 'MZ and nothing else'; error = 'too short'; bytes = [byte[]](0x4D, 0x5A) })) {
    It "refuses $($case.n)" {
      $f = New-Planted $case.bytes
      $r = Test-RunnableImage $f
      $r.Ok | Should Be $false
      $r.Error | Should Match $case.error
    }
  }

  It 'refuses an image whose e_lfanew points outside the file' {
    $f = New-Patched ([byte[]](0xFF, 0xFF, 0xFF, 0x7F)) 0x3C
    $r = Test-RunnableImage $f
    $r.Ok | Should Be $false
    $r.Error | Should Match 'outside the file'
  }
  It 'refuses an image with no PE signature' {
    $f = New-Patched ([byte[]](0x58, 0x58)) 0 -FromPe
    $r = Test-RunnableImage $f
    $r.Ok | Should Be $false
    $r.Error | Should Match 'no PE signature'
  }
  It 'refuses a 32-bit (I386) image' {
    $f = New-Patched ([byte[]](0x4C, 0x01)) 4 -FromPe
    $r = Test-RunnableImage $f
    $r.Ok | Should Be $false
    $r.Error | Should Match 'machine 0x014C'
  }
  It 'refuses an image for the other 64-bit architecture' {
    # ARM64 on x64 (on an ARM64 OS, AMD64 is accepted, so the test is the one
    # for an image of neither architecture, IA64).
    $m = if (Get-OsIsArm64) { [byte[]](0x00, 0x02) } else { [byte[]](0x64, 0xAA) }
    $f = New-Patched $m 4 -FromPe
    $r = Test-RunnableImage $f
    $r.Ok | Should Be $false
    $r.Error | Should Match 'machine'
  }
  It 'refuses a DLL' {
    $f = New-Patched ([byte[]](0x22, 0x20)) 22 -FromPe
    $r = Test-RunnableImage $f
    $r.Ok | Should Be $false
    $r.Error | Should Match 'not an executable'
  }
  It 'refuses an image with a PE32 optional header' {
    $f = New-Patched ([byte[]](0x0B, 0x01)) 24 -FromPe
    $r = Test-RunnableImage $f
    $r.Ok | Should Be $false
    $r.Error | Should Match 'PE32\+'
  }
  It 'refuses a file it cannot read' {
    $r = Test-RunnableImage (Join-Path $script:dir 'nothing-here.exe')
    $r.Ok | Should Be $false
    $r.Error | Should Match 'cannot read'
  }

  It 'Get-McpServerVersion starts nothing for a text-filled exe, and says it is not a Noted server executable' {
    $global:StubStarts = @()
    function global:Start-CheckedProcess { $global:StubStarts += $args[0].FileName; throw 'stubbed start' }
    $text = New-Planted ([Text.Encoding]::ASCII.GetBytes('competing bytes, long enough to pass the length check, so it is the header that is refused'))
    $r = Get-McpServerVersion $text (Join-Path $script:dir 'probe1') 3
    $r.Ok | Should Be $false
    $r.Error | Should Match 'not a Noted server executable'
    @($global:StubStarts).Count | Should Be 0
    # The control: the stub does see a start of a real image, so the empty list above means something.
    $r = Get-McpServerVersion $script:good (Join-Path $script:dir 'probe2') 3
    $r.Ok | Should Be $false
    @($global:StubStarts).Count | Should Be 1
    $global:StubStarts[0] | Should Be $script:good
  }
  It 'Start-CheckedProcess refuses a text-filled exe by throwing, before CreateProcess' {
    $text = New-Planted ([Text.Encoding]::ASCII.GetBytes('x'))
    { Invoke-CheckedStart $text } | Should Throw 'refusing to start'
  }
  It 'Start-ScratchExe refuses a text-filled exe by throwing' {
    $text = New-Planted ([Text.Encoding]::ASCII.GetBytes('x'))
    { Start-ScratchExe $text } | Should Throw 'refusing to start'
  }
  It 'Start-ScratchExe refuses an exe outside the temp folder, even a real image' {
    $real = Join-Path $env:SystemRoot 'System32\whoami.exe'
    { Start-ScratchExe $real } | Should Throw 'outside the temp folder'
  }

  It 'starts the child with the error mode 0x8003 inherited, and puts the old mode back' {
    $r = Get-LaunchedErrorMode $script:good
    ($r.Child -band 0x8003) | Should Be 0x8003
    $r.After | Should Be $r.Before
  }
}

Describe 'the dialog events of a run' {
  It 'finds a Wow64 1109 and an Application Popup event that name a scratch path, and no other' {
    $root = Join-Path ([IO.Path]::GetTempPath()) 'noted-dialog-scratch'
    $events = @(
      (New-Object PSObject -Property @{ Message = "The application $root\x\noted_mcp.exe could not be started" }),
      (New-Object PSObject -Property @{ Message = "The application $($root.ToUpper())\y.exe could not be started" }),
      (New-Object PSObject -Property @{ Message = 'The application C:\Program Files\Other\other.exe could not be started' }))
    $q = { param($since) $events }.GetNewClosure()
    @(Get-DialogEvent (Get-Date) @($root) $q).Count | Should Be 2
    @(Get-DialogEvent (Get-Date) @() $q).Count | Should Be 0
  }
  It 'reads the real logs without failing' {
    { Get-DialogEvent (Get-Date).AddSeconds(-1) @([IO.Path]::GetTempPath()) | Out-Null } | Should Not Throw
  }
}

Describe 'the imported script functions' {
  It 'are removed again, so a later call cannot reach a script default such as the real LOCALAPPDATA' {
    Remove-ImportedScriptFunction
    @($global:NotedImported).Count | Should Be 0
    Get-Command Install-McpServer -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    Get-Command Get-McpServerVersion -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    Get-Command Write-DesktopConfig -ErrorAction SilentlyContinue | Should BeNullOrEmpty
  }
}

# Last: the run's own check that no program it started left a dialog.
Describe 'no Windows dialog was shown for a program this run started' {
  It 'left no Wow64 1109 or Application Popup event that names a scratch path' {
    $found = @(Get-DialogEvent $script:suiteStart @([IO.Path]::GetTempPath()))
    ($found | ForEach-Object { "$($_.TimeCreated) $($_.ProviderName) $(([string]$_.Message) -replace '\s+', ' ')" }) -join "`n" | Should BeNullOrEmpty
  }
}
