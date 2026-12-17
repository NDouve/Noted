# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# The MCP server installer, shared by register-mcp.ps1 and package-windows.ps1
# (dot-sourced; it defines functions only). It ships in the package beside
# register-mcp.ps1.

# Reads the headers of $Path and says whether it is a program image Windows
# can run on this machine: 'MZ', an e_lfanew inside the file, 'PE\0\0', a
# 64-bit optional header, an executable (not a DLL) and a Machine of this
# OS's architecture (AMD64 0x8664 or ARM64 0xAA64; ARM64 Windows also runs
# AMD64 images). Starts nothing. Returns @{ Ok; Error }. Never throws.
# Anything that may start a file checks it with this first: a file that is
# not an image (text, a half-written copy, a wrong-architecture build) must
# be refused here, never handed to CreateProcess, which can show a dialog.
function Test-RunnableImage([string]$Path) {
  $fs = $null
  try {
    $fs = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
    $len = $fs.Length
    if ($len -lt 64) { return @{ Ok = $false; Error = 'too short to be a program image' } }
    $head = New-Object byte[] 64
    if ($fs.Read($head, 0, 64) -ne 64) { return @{ Ok = $false; Error = 'too short to be a program image' } }
    if ($head[0] -ne 0x4D -or $head[1] -ne 0x5A) { return @{ Ok = $false; Error = 'no MZ header' } }
    $lfanew = [BitConverter]::ToInt32($head, 0x3C)
    # The PE header (signature, file header, the optional header's magic) must lie inside the file.
    if ($lfanew -lt 64 -or $lfanew -gt $len - 26) { return @{ Ok = $false; Error = 'the PE header offset is outside the file' } }
    [void]$fs.Seek($lfanew, 'Begin')
    $pe = New-Object byte[] 26
    if ($fs.Read($pe, 0, 26) -ne 26) { return @{ Ok = $false; Error = 'the PE header is cut short' } }
    if ($pe[0] -ne 0x50 -or $pe[1] -ne 0x45 -or $pe[2] -ne 0 -or $pe[3] -ne 0) { return @{ Ok = $false; Error = 'no PE signature' } }
    $machine = [BitConverter]::ToUInt16($pe, 4)
    $characteristics = [BitConverter]::ToUInt16($pe, 22)
    $magic = [BitConverter]::ToUInt16($pe, 24)
    $os = $null
    try { $os = [string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture } catch { }
    if (-not $os) { $os = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE } }
    $ok = switch -Regex ($os) {
      '^(X64|AMD64)$' { @(0x8664) }
      '^ARM64$' { @(0xAA64, 0x8664) }
      default { @() }
    }
    if (-not $ok) { return @{ Ok = $false; Error = "this OS's architecture ($os) is not one a Noted server runs on" } }
    if ($ok -notcontains [int]$machine) { return @{ Ok = $false; Error = ('the image is for machine 0x{0:X4}, not this OS ({1})' -f $machine, $os) } }
    if ($magic -ne 0x20B) { return @{ Ok = $false; Error = 'not a 64-bit (PE32+) image' } }
    if (($characteristics -band 0x0002) -eq 0 -or ($characteristics -band 0x2000) -ne 0) { return @{ Ok = $false; Error = 'not an executable image' } }
    return @{ Ok = $true; Error = $null }
  } catch {
    return @{ Ok = $false; Error = "cannot read it: $($_.Exception.Message)" }
  } finally {
    if ($fs) { $fs.Dispose() }
  }
}

# Starts the program in $Psi, the one way a script in this folder starts one:
# refuses (throws, starts nothing) a file Test-RunnableImage does not pass,
# sets the error mode SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX |
# SEM_NOOPENFILEERRORBOX (0x8003) in this process before CreateProcess, so
# the child inherits it (CREATE_DEFAULT_ERROR_MODE is not passed) and a
# failed start is an exception here, never a Windows dialog, and puts the
# old mode back afterwards. Returns the process; throws on a refusal or a
# failed start.
function Start-CheckedProcess([Diagnostics.ProcessStartInfo]$Psi) {
  $check = Test-RunnableImage $Psi.FileName
  if (-not $check.Ok) { throw "refusing to start '$($Psi.FileName)': $($check.Error)" }
  if (-not ('NotedErrorMode' -as [type])) {
    Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class NotedErrorMode { [DllImport("kernel32.dll")] public static extern uint SetErrorMode(uint mode); }'
  }
  $old = [NotedErrorMode]::SetErrorMode(0x8003)
  try {
    [void][NotedErrorMode]::SetErrorMode($old -bor 0x8003)
    [Diagnostics.Process]::Start($Psi)
  } finally {
    [void][NotedErrorMode]::SetErrorMode($old)
  }
}

# Asks the server at $Exe who it is: starts it with $EmptyDir as its data
# folder, alias folder, APPDATA and LOCALAPPDATA (so nothing real is read),
# sends `initialize` and reads the answer. Returns @{ Ok; Name; Version;
# Error }. Never throws; kills only the process it started and removes
# $EmptyDir afterwards. A file that is not a program image for this machine
# (Test-RunnableImage) is not started at all: Error says it is not a Noted
# server executable. It is started only through Start-CheckedProcess.
function Get-McpServerVersion([string]$Exe, [string]$EmptyDir, [int]$TimeoutSec = 10) {
  $p = $null
  try {
    $image = Test-RunnableImage $Exe
    if (-not $image.Ok) { return @{ Ok = $false; Error = "not a Noted server executable ($($image.Error))" } }
    New-Item -ItemType Directory -Force $EmptyDir | Out-Null
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = "--data-dir `"$EmptyDir`" --alias-dir `"$EmptyDir`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['APPDATA'] = $EmptyDir
    $psi.EnvironmentVariables['LOCALAPPDATA'] = $EmptyDir
    $p = Start-CheckedProcess $psi
    $null = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"noted-install","version":"1"}}}')
    $p.StandardInput.Flush()
    $task = $p.StandardOutput.ReadLineAsync()
    if (-not $task.Wait($TimeoutSec * 1000)) { return @{ Ok = $false; Error = 'no answer to initialize' } }
    $line = $task.Result
    if (-not $line) { return @{ Ok = $false; Error = 'the server closed its output without answering' } }
    # ConvertFrom-Json: both Windows PowerShell and PowerShell 7 have it.
    $info = ($line | ConvertFrom-Json).result.serverInfo
    if (-not $info) { return @{ Ok = $false; Error = 'the answer has no serverInfo' } }
    return @{ Ok = $true; Name = [string]$info.name; Version = [string]$info.version; Error = $null }
  } catch {
    return @{ Ok = $false; Error = $_.Exception.Message }
  } finally {
    if ($p) {
      try { $p.StandardInput.Close() } catch { }
      try { if (-not $p.WaitForExit(2000)) { $p.Kill(); [void]$p.WaitForExit(2000) } } catch { }
      try { $p.Dispose() } catch { }
    }
    Remove-Item -LiteralPath $EmptyDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

# Installs the MCP server $Source as $Root\Noted\mcp\noted_mcp.exe, which is
# what Claude sessions run (a self-contained `dart compile exe` output;
# nothing else is needed beside it), even while sessions run it: Windows
# refuses to overwrite or delete a running exe but lets it be renamed, so the
# old copy is renamed aside (noted_mcp.old-<guid>.exe, deleted by a later
# install once nothing runs it) and the new one moved in. The new copy is
# staged beside it, checked by hash and by asking it who it is, first. Nothing
# is overwritten: every move is a plain move, and a failed step puts the old
# name back. Returns the path of a copy that was checked (or the old one,
# kept), or $null when there is none or the file at the path was not checked
# as the server. Sets $Status.Ran when there is a root, so a caller can tell
# "no root" from "ran and failed or skipped"; $Status.ExpectVersion, if the
# finder sets it, is the version the source must report.
# Never throws. $FindSource, if given, is called under the lock to find the
# source (it may throw or return nothing). $script:InstallHook, when set (tests
# only), is called with the name of each step after it ran.
function Install-McpServer([string]$Source, [string]$Root = $env:LOCALAPPDATA, [string]$ExpectVersion, [int]$LockWait = 60, [string]$ProbeRoot = [IO.Path]::GetTempPath(), [int]$ProbeTimeout = 10, [scriptblock]$FindSource, [hashtable]$Status) {
  if (-not $Root) { return $null }
  # A root was given: a caller that gets no path back must not register
  # anything in its place (no lock, a failed check, a lost race).
  if ($Status) { $Status.Ran = $true }
  $dir = Join-Path $Root 'Noted\mcp'
  $stable = Join-Path $dir 'noted_mcp.exe'
  $hook = $script:InstallHook
  $lock = $null
  # The verified copy, held open (see Open-Guard); disposed in the finally.
  $guard = $null
  # Only these names are ever touched, by exact name.
  $reStaged = '^noted_mcp\.new-[0-9a-f]{32}\.exe$'
  $reAside = '^noted_mcp\.old-[0-9a-f]{32}\.exe$'
  $reGone = '^noted_mcp\.gone-[0-9a-f]{32}\.exe$'
  $reLegacy = '^noted_mcp\.exe\.tmp$|^noted_mcp\.exe~RF[0-9a-f]+\.TMP$'

  function Step([string]$Name) { if ($hook) { & $hook $Name | Out-Null } }
  function NewName([string]$Kind) { Join-Path $dir "noted_mcp.$Kind-$([guid]::NewGuid().ToString('N')).exe" }
  # Five tries, 200 ms apart (an antivirus scan or an indexer may hold a file
  # for a moment); a name that already exists is not retried.
  function Retry([scriptblock]$Do) {
    for ($i = 1; ; $i++) {
      try { return (& $Do) } catch {
        $e = $_.Exception
        if ($e.InnerException) { $e = $e.InnerException }
        if ($i -ge 5 -or $e.HResult -eq -2147024816 -or $e.HResult -eq -2147024713) { throw }
        Start-Sleep -Milliseconds 200
      }
    }
  }
  function Get-Sha([string]$Path) {
    Retry {
      $fs = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]'Read, Delete'))
      try { [BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash($fs)) } finally { $fs.Dispose() }
    }
  }
  function Move-Plain([string]$From, [string]$To) { Retry { [IO.File]::Move($From, $To) } | Out-Null }
  function Remove-Plain([string]$Path) { try { Retry { [IO.File]::Delete($Path) } | Out-Null; $true } catch { $false } }
  function Get-Entries([string]$Pattern) {
    @(Get-ChildItem -LiteralPath $dir -Filter 'noted_mcp.*' -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $Pattern })
  }
  function Probe([string]$Exe) {
    Get-McpServerVersion $Exe (Join-Path $ProbeRoot "noted-mcp-probe-$([guid]::NewGuid().ToString('N'))") $ProbeTimeout
  }
  # A path as a single-quoted PowerShell string's content.
  function Quote([string]$Path) { $Path.Replace("'", "''") }
  # Moves the newest aside that answers as the server back to the stable name
  # and checks it by hash afterwards. Returns 'ok', 'mismatch' (moved, but it
  # is not the file that was moved: nothing is registered from it) or 'none'.
  function Restore-Aside {
    foreach ($a in @(Get-Entries $reAside | Sort-Object LastWriteTimeUtc -Descending)) {
      $r = Probe $a.FullName
      if (-not ($r.Ok -and $r.Name -ceq 'noted')) { continue }
      try {
        $before = Get-Sha $a.FullName
        Move-Plain $a.FullName $stable
        Step 'restored'
        $after = $null
        try { $after = Get-Sha $stable } catch { }
        if ($after -ne $before) {
          Write-Host "The previous MCP copy was put back at $stable but does not match what was moved; it was not checked as the server. Run package-windows.ps1 or register-mcp.ps1 again."
          return 'mismatch'
        }
        Write-Host "Restored the previous MCP copy: $stable"
        return 'ok'
      } catch { return 'none' }
    }
    return 'none'
  }
  function Write-NoCopy {
    $a = @(Get-Entries $reAside | Sort-Object LastWriteTimeUtc -Descending) | Select-Object -First 1
    if ($a) {
      Write-Host "There is no MCP copy at $stable. The previous copy is kept; put it back with:"
      Write-Host "  Move-Item -LiteralPath '$(Quote $a.FullName)' -Destination '$(Quote $stable)'"
      Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
    } else {
      Write-Host "There is no MCP copy at $stable and no previous copy to restore. Run package-windows.ps1 or register-mcp.ps1 again with a built noted_mcp.exe."
    }
  }
  function Get-Result { if (Test-Path -LiteralPath $stable) { $stable } else { $null } }
  # Holds the copy at the name open, readable but not writable, renamable or
  # deletable by anyone else, so it cannot be replaced while it is checked and
  # while the old copies are swept; nothing is registered from a file that was
  # not hashed through this handle.
  function Open-Guard {
    try { Retry { New-Object IO.FileStream($stable, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read) } } catch { $null }
  }
  function Get-GuardSha($Held) {
    $Held.Position = 0
    [BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash($Held))
  }
  # The path of a copy that was kept after a refresh failed or was skipped,
  # only if it answers as the Noted server with the expected version (the
  # same probe the new copy passed); otherwise no path.
  # The copy is held open (see Open-Guard) before it is probed, and, when the
  # caller asked for it ($Status.Hold), stays held in $Status.Guard for the
  # caller to release after it registered the path.
  function Get-Checked {
    if (-not (Test-Path -LiteralPath $stable)) { return $null }
    if ($Status -and $Status.RequireVersion -and -not $ExpectVersion) {
      Write-Host "The existing copy at $stable is not used: no expected version is known to check it against."
      return $null
    }
    $g = Open-Guard
    if (-not $g) {
      Write-Host "The existing copy at $stable could not be held open to check it (another program may hold it open without sharing), so it is not used."
      return $null
    }
    $u = Probe $stable
    if (-not ($u.Ok -and $u.Name -ceq 'noted')) {
      $g.Dispose()
      Write-Host "The existing copy at $stable does not answer as the Noted server ($($u.Error)); another program may hold it open without sharing, so it is not used."
      return $null
    }
    if ($ExpectVersion -and $u.Version -cne $ExpectVersion) {
      $g.Dispose()
      Write-Host "The existing copy at $stable is version $($u.Version), not the expected $ExpectVersion, so it is not used."
      return $null
    }
    if ($Status -and $Status.Hold) {
      if ($Status.Guard) { $Status.Guard.Dispose() }
      $Status.Guard = $g
    } else { $g.Dispose() }
    $stable
  }

  try {
    New-Item -ItemType Directory -Force $dir | Out-Null

    # 0. Lock: one install at a time. The handle deletes the file on close, so
    # a killed install leaves nothing behind.
    $lockPath = Join-Path $dir 'noted_mcp.install.lock'
    $until = [DateTime]::UtcNow.AddSeconds($LockWait)
    while (-not $lock) {
      try {
        $lock = New-Object IO.FileStream($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose)
      } catch {
        if ([DateTime]::UtcNow -ge $until) { break }
        Start-Sleep -Milliseconds 250
      }
    }
    if (-not $lock) {
      Write-Host "Another install of the MCP server is running; this one was skipped (the MCP copy was not changed): $stable"
      return (Get-Checked)
    }
    Step '0'

    # A missing copy with a previous copy aside (a kill or a failed step left
    # it) is put back first, whatever the source turns out to do.
    if (-not (Test-Path -LiteralPath $stable)) {
      if ((Restore-Aside) -eq 'mismatch') { return $null }
    }

    # 1 and 2. Find the source, stage a copy of it and ask the copy who it is.
    $staged = $null
    $hash = $null
    $version = $null
    $problem = $null
    $changed = $null
    try {
      if ($FindSource) { $Source = & $FindSource }
      # The finder may know the version the package declares (it is a file
      # beside the exe in a release folder).
      if ($Status -and $Status.ExpectVersion) {
        # A version read before the lock must still be the package's now.
        if ($ExpectVersion -and $ExpectVersion -cne [string]$Status.ExpectVersion) { $changed = "the package changed while this waited for the lock (its server version was $ExpectVersion, now $($Status.ExpectVersion))" }
        else { $ExpectVersion = [string]$Status.ExpectVersion }
      }
      if (-not $Source) { throw 'no noted_mcp.exe to install was found' }
      if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) { throw "$Source does not exist" }
      $hash = Get-Sha $Source
      $staged = NewName 'new'
      [IO.File]::Copy($Source, $staged)
      $fs = [IO.File]::Open($staged, 'Open', 'ReadWrite', 'None')
      try { $fs.Flush($true) } finally { $fs.Dispose() }
      Step 'copied'
      if ((Get-Sha $staged) -ne $hash) { throw 'the copy does not match the source' }
      Step '1'
      $r = Probe $staged
      if (-not $r.Ok) { throw "the server did not answer: $($r.Error)" }
      if ($r.Name -cne 'noted') { throw "the program answers as '$($r.Name)', not as the Noted server" }
      if ($ExpectVersion -and $r.Version -cne $ExpectVersion) { throw "the server is version $($r.Version), expected $ExpectVersion" }
      $version = $r.Version
      Step '2'
    } catch {
      $problem = $_.Exception.Message
      if ($staged) { [void](Remove-Plain $staged) }
    }
    if ($changed) {
      if ($staged) { [void](Remove-Plain $staged) }
      Write-Host "The MCP server was NOT installed ($changed); nothing was changed, and no path is used. Run this again."
      return $null
    }
    if ($problem) {
      if (Test-Path -LiteralPath $stable) {
        # The existing copy is returned only if it answers as the server, with
        # the version the source was held to (a copy of another version is not
        # a fallback).
        $kept = Get-Checked
        if ($kept) {
          Write-Host "The MCP copy was NOT refreshed ($problem); the existing copy is untouched: $stable"
          return $kept
        }
        Write-Host "The MCP copy was NOT refreshed ($problem), and the existing copy at $stable is not used."
        return $null
      }
      Write-Host "The MCP server was NOT installed ($problem); there is no copy at $stable."
      Write-NoCopy
      return $null
    }

    # 3 to 5. Compare with the existing copy, then swap.
    $verified = $hash
    $state = 'installed'
    if (Test-Path -LiteralPath $stable) {
      try { $oldHash = Get-Sha $stable } catch {
        [void](Remove-Plain $staged)
        Write-Host "The MCP copy was NOT refreshed (it cannot be read: $($_.Exception.Message)); the old copy is kept: $stable"
        return (Get-Checked)
      }
      if ($oldHash -eq $hash) {
        [void](Remove-Plain $staged)
        $state = 'unchanged'
      } else {
        Step '3'
        # (a) Still the copy that was compared?
        $again = $null
        try { $again = Get-Sha $stable } catch { }
        if ($again -ne $oldHash) {
          [void](Remove-Plain $staged)
          Write-Host "The MCP copy was NOT refreshed (it changed while this ran, and the new file was not checked as the server); nothing was changed: $stable"
          return $null
        }
        Step '5a'
        # (a') Pre-flight: the staged copy must be movable.
        $ready = NewName 'new'
        try { Move-Plain $staged $ready } catch {
          [void](Remove-Plain $staged)
          Write-Host "The MCP copy was NOT refreshed (the new copy cannot be moved: $($_.Exception.Message)); the old copy is kept: $stable"
          return (Get-Checked)
        }
        $staged = $ready
        Step '5a2'
        # (b) The old copy goes aside.
        $aside = NewName 'old'
        try { Move-Plain $stable $aside } catch {
          [void](Remove-Plain $staged)
          Write-Host "The MCP copy was NOT refreshed (the old copy cannot be renamed: $($_.Exception.Message)); it is kept: $stable"
          return (Get-Checked)
        }
        # What went aside must be the copy that was compared; anything else
        # was put at the name in between. It goes back to the name (a plain
        # move, so nothing is overwritten); if that fails, it is kept as
        # noted_mcp.unexpected-<guid>.exe, which nothing sweeps; if that fails
        # too, it stays where it is, and the sweep deletes an old-* file only
        # when it answers as the Noted server, so unchecked bytes are never
        # deleted.
        $asideHash = $null
        try { $asideHash = Get-Sha $aside } catch { }
        if ($asideHash -ne $oldHash) {
          Step 'unexpected'
          $kept = $aside
          try { Move-Plain $aside $stable; $kept = $stable } catch {
            $other = Join-Path $dir "noted_mcp.unexpected-$([guid]::NewGuid().ToString('N')).exe"
            try { Move-Plain $aside $other; $kept = $other } catch { }
          }
          [void](Remove-Plain $staged)
          Write-Host "The MCP copy was NOT refreshed: the file at $stable was not the copy that was checked (another program replaced it). It was not deleted or checked as the server; it is now at $kept. Look at it, and run package-windows.ps1 or register-mcp.ps1 again."
          return $null
        }
        Step '5b'
        # (c) The new copy takes the name.
        try { Move-Plain $staged $stable } catch {
          $why = $_.Exception.Message
          if (Test-Path -LiteralPath $stable) {
            [void](Remove-Plain $staged)
            Write-Host "The MCP copy was NOT refreshed (another program put a file at $stable first; it was kept, not checked as the server, and the old copy is beside it as $aside). Existing registrations point at that file. To put the old copy back, move the file at $stable away, then:"
            Write-Host "  Move-Item -LiteralPath '$(Quote $aside)' -Destination '$(Quote $stable)'"
            Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
            return $null
          }
          try {
            Move-Plain $aside $stable
            [void](Remove-Plain $staged)
            Write-Host "The MCP copy was NOT refreshed ($why); the old copy was put back: $stable"
          } catch {
            Write-Host "The MCP copy could NOT be put back after a failed refresh ($why). The old copy is kept as $aside. Restore it with:"
            Write-Host "  Move-Item -LiteralPath '$(Quote $aside)' -Destination '$(Quote $stable)'"
            Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
          }
          return (Get-Checked)
        }
        Step '5c'
        # (d) Held first, then hashed through the handle, so a replacement
        # after the check cannot happen; one before the hold is a mismatch.
        $guard = Open-Guard
        $now = $null
        if ($guard) { try { $now = Get-GuardSha $guard } catch { } }
        if ($now -ne $hash) {
          if ($guard) { $guard.Dispose(); $guard = $null }
          # Not the bytes that were checked. They are kept (never deleted,
          # never registered) as noted_mcp.unexpected-<guid>.exe, and the
          # previous copy goes back to the name; where it cannot, the repair
          # command is printed.
          Step 'mismatch'
          $other = Join-Path $dir "noted_mcp.unexpected-$([guid]::NewGuid().ToString('N')).exe"
          $moved = $false
          try { Move-Plain $stable $other; $moved = $true } catch { }
          $back = $false
          if ($moved) { try { Move-Plain $aside $stable; $back = $true } catch { } }
          if ($back) {
            $again = $null
            try { $again = Get-Sha $stable } catch { }
            if ($again -eq $oldHash) {
              Write-Host "The MCP copy at $stable does not match the new server (another program changed it after it was checked). Those bytes are kept as $other; the previous copy was put back. Look at it, and run package-windows.ps1 or register-mcp.ps1 again."
              return (Get-Checked)
            }
            Write-Host "The MCP copy at $stable does not match the new server; the previous copy was put back but does not match what was moved, so it is not used. The bytes found are kept as $other. Run package-windows.ps1 or register-mcp.ps1 again."
            return $null
          }
          Write-Host "The MCP copy at $stable does not match the new server (another program changed it after it was checked); nothing was deleted, and no path is used."
          if ($moved) {
            Write-Host "Those bytes are kept as $other. The previous copy is kept as $aside. Put it back with:"
            Write-Host "  Move-Item -LiteralPath '$(Quote $aside)' -Destination '$(Quote $stable)'"
          } else {
            Write-Host "They could not be moved aside. The previous copy is kept as $aside. Move the file at $stable away, then put the previous copy back with:"
            Write-Host "  Move-Item -LiteralPath '$(Quote $aside)' -Destination '$(Quote $stable)'"
          }
          Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
          return $null
        }
        Step '5d'
      }
    } else {
      # 4. No copy at all: the new one takes the name. If another program took
      # it first, that file was not checked, so no path comes back.
      Step '4'
      try { Move-Plain $staged $stable } catch {
        [void](Remove-Plain $staged)
        Write-Host "The MCP copy could NOT be made at ${stable}: $($_.Exception.Message)"
        return $null
      }
      Step '5c'
    }

    # 6. Sweep: only behind a copy that is the probed server.
    # The verified copy is held open (readable, not writable, renamable or
    # deletable by anyone else) from the check to the end of the sweep, so it
    # cannot be replaced while the old copies are probed and deleted; the path
    # comes back only if the held file still is the verified one.
    # (After a swap it is already held, from step (d).)
    if (-not $guard) { $guard = Open-Guard }
    try {
      $current = $null
      if ($guard) { try { $current = Get-GuardSha $guard } catch { } }
      if ($current -ne $verified) {
        Write-Host "The MCP copy at $stable is not the server that was checked; nothing was deleted. Run package-windows.ps1 or register-mcp.ps1 again."
        return $null
      }
      Step 'sweep'
      foreach ($pattern in $reStaged, $reLegacy) {
        foreach ($f in @(Get-Entries $pattern)) { [void](Remove-Plain $f.FullName) }
      }
      # An aside is deleted only if it answers as the Noted server: a file that
      # does not was not checked, and may be bytes another program put there.
      # What a kill left in quarantine goes back to an aside name first.
      foreach ($f in @(Get-Entries $reGone)) { try { Move-Plain $f.FullName (NewName 'old') } catch { } }
      foreach ($f in @(Get-Entries $reAside)) {
        $h0 = $null; try { $h0 = Get-Sha $f.FullName } catch { }
        $r = Probe $f.FullName
        $h1 = $null; try { $h1 = Get-Sha $f.FullName } catch { }
        if (-not ($r.Ok -and $r.Name -ceq 'noted' -and $h0 -and $h0 -eq $h1)) {
          Write-Host "Kept $($f.FullName): it does not answer as the Noted server, so it is not deleted."
          continue
        }
        Step 'probed'
        # The file at the name may have changed since the probe, so it is
        # renamed to a name only this run knows, checked there, and deleted
        # only if it still is the file that was probed; anything else is kept.
        $gone = NewName 'gone'
        try { Move-Plain $f.FullName $gone } catch { Write-Host "Kept $($f.FullName): it could not be renamed to be deleted."; continue }
        Step 'gone'
        # Held with no sharing (readable, deletable by this handle only):
        # what is hashed through the handle is exactly what its delete
        # removes. A file that cannot be held (a running exe) goes back to an
        # aside name. Nothing is ever deleted by a handle that was not hashed.
        $sh = $null
        try {
          if (-not ('NotedFileHold' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class NotedFileHold {
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool SetFileInformationByHandle(SafeFileHandle handle, int infoClass, ref byte info, int size);
  public static SafeFileHandle Open(string path) { return CreateFileW(path, 0x80000000u | 0x00010000u, 0, IntPtr.Zero, 3, 0x80, IntPtr.Zero); }
  public static bool Delete(SafeFileHandle handle) { byte on = 1; return SetFileInformationByHandle(handle, 4, ref on, 1); }
}
"@
          }
          $sh = [NotedFileHold]::Open($gone)
          if ($sh.IsInvalid) { $sh = $null }
        } catch { $sh = $null }
        if (-not $sh) { try { Move-Plain $gone (NewName 'old') } catch { }; continue }
        $gs = New-Object IO.FileStream($sh, [IO.FileAccess]::Read)
        $h2 = $null; try { $h2 = Get-GuardSha $gs } catch { }
        Step 'gone-hashed'
        if ($h2 -eq $h0) {
          $deleted = $false
          try { $deleted = [NotedFileHold]::Delete($sh) } catch { }
          $gs.Dispose()
          # A file that is still there (a running exe cannot be deleted) is an aside again.
          if (Test-Path -LiteralPath $gone) { try { Move-Plain $gone (NewName 'old') } catch { } }
          continue
        }
        # Not the file that was probed: it is kept, never deleted. Renamed to
        # unexpected-*; where that fails it stays at the private name, which
        # the next sweep turns into an aside.
        $gs.Dispose()
        Step 'mismatch-closed'
        $other = NewName 'unexpected'
        try { Move-Plain $gone $other; Write-Host "Kept ${other}: the file at $($f.FullName) was changed after it was checked, so it was not deleted." }
        catch { Write-Host "Kept ${gone}: the file at $($f.FullName) was changed after it was checked, so it was not deleted; the next install sweeps it." }
      }
      Step '6'
      $after = $null
      try { $after = Get-GuardSha $guard } catch { }
      if ($after -ne $verified) {
        Write-Host "The MCP copy at $stable is not the server that was checked; no path is used. Run package-windows.ps1 or register-mcp.ps1 again."
        return $null
      }
      # The caller registers the path, so the copy stays held until it says so.
      if ($Status -and $Status.Hold) {
        if ($Status.Guard) { $Status.Guard.Dispose() }
        $Status.Guard = $guard
        $guard = $null
      }
    } finally {
      if ($guard) { $guard.Dispose(); $guard = $null }
    }

    if ($state -eq 'unchanged') { Write-Host "MCP server $version is up to date: $stable" }
    else { Write-Host "Installed MCP server ${version}: $stable" }
    return (Get-Result)
  } catch {
    Write-Host "The MCP server was NOT installed: $($_.Exception.Message)"
    return (Get-Checked)
  } finally {
    if ($guard) { $guard.Dispose() }
    if ($lock) { $lock.Dispose() }
  }
}
