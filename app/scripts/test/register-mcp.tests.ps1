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
function Get-RegisterTargets([string]$App) {
  @{
    AppData         = Join-Path $App 'roaming'
    LocalAppData    = Join-Path $App 'local'
    ClaudeCommand   = New-FakeClaude (Join-Path $App 'fakebin')
    ClaudeConfigDir = Join-Path $App 'claudecfg'
  }
}

foreach ($name in 'register-mcp.ps1', 'package-windows.ps1') {
  Describe "Update-McpCopy in $name" {
    Import-ScriptFunction (Join-Path $scripts $name) 'Update-McpCopy'

    BeforeEach {
      $ErrorActionPreference = 'Stop'  # as the scripts run
      $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
      $script:src = Join-Path $script:root 'src\noted_mcp.exe'
      $script:dest = Join-Path $script:root 'local\Noted\mcp\noted_mcp.exe'
      New-Exe $script:src 'new'
    }

    It 'returns null without a LOCALAPPDATA root' {
      Update-McpCopy $script:src '' 6>$null | Should BeNullOrEmpty
    }

    It 'is the same function in both scripts' {
      $a = (Get-ScriptFunctionText (Join-Path $scripts 'register-mcp.ps1') 'Update-McpCopy') -replace "`r`n", "`n"
      $b = (Get-ScriptFunctionText (Join-Path $scripts 'package-windows.ps1') 'Update-McpCopy') -replace "`r`n", "`n"
      $a | Should BeExactly $b
    }

    It 'leaves an up-to-date copy alone, even when a process holds it' {
      New-Exe $script:dest 'new'
      $h = Hold $script:dest
      try {
        $out = Update-McpCopy $script:src (Join-Path $script:root 'local') 2>$null 6>&1
      } finally { $h.Dispose() }
      ($out | Where-Object { $_ -is [string] }) | Should Be $script:dest
      ($out | Out-String) | Should Match 'up to date'
      ($out | Out-String) | Should Not Match 'NOT refreshed'
      Test-Path "$($script:dest).tmp" | Should Be $false
    }

    It 'makes the first copy' {
      $r = Update-McpCopy $script:src (Join-Path $script:root 'local') 6>$null
      $r | Should Be $script:dest
      Read-Text $script:dest | Should Be 'new'
      Test-Path "$($script:dest).tmp" | Should Be $false
    }

    It 'refreshes an older copy' {
      New-Exe $script:dest 'old'
      Update-McpCopy $script:src (Join-Path $script:root 'local') 6>$null | Out-Null
      Read-Text $script:dest | Should Be 'new'
    }

    It 'keeps a held copy and returns its path' {
      New-Exe $script:dest 'old'
      $h = Hold $script:dest
      try {
        $out = Update-McpCopy $script:src (Join-Path $script:root 'local') 2>$null 6>&1
      } finally { $h.Dispose() }
      ($out | Where-Object { $_ -is [string] }) | Should Be $script:dest
      ($out | Out-String) | Should Match 'NOT refreshed because a process holds it'
      Read-Text $script:dest | Should Be 'old'
      Test-Path "$($script:dest).tmp" | Should Be $false
    }

    It 'keeps the existing copy when the copy fails' {
      New-Exe $script:dest 'old'
      $missing = Join-Path $script:root 'src\gone.exe'
      $out = Update-McpCopy $missing (Join-Path $script:root 'local') 2>$null 6>&1
      ($out | Where-Object { $_ -is [string] }) | Should Be $script:dest
      ($out | Out-String) | Should Match 'existing copy is untouched'
      Read-Text $script:dest | Should Be 'old'
    }

    It 'keeps the existing copy when the hash check fails' {
      New-Exe $script:dest 'old'
      Mock Copy-Item { [IO.File]::WriteAllText($Destination, 'corrupt') }
      $out = Update-McpCopy $script:src (Join-Path $script:root 'local') 2>$null 6>&1
      ($out | Where-Object { $_ -is [string] }) | Should Be $script:dest
      ($out | Out-String) | Should Match 'does not match the source'
      Read-Text $script:dest | Should Be 'old'
      Test-Path "$($script:dest).tmp" | Should Be $false
    }

    It 'returns null when the copy fails and there is no copy' {
      $r = Update-McpCopy (Join-Path $script:root 'src\gone.exe') (Join-Path $script:root 'local') 2>$null 6>$null
      $r | Should BeNullOrEmpty
      Test-Path $script:dest | Should Be $false
    }
  }
}

Describe 'register-mcp.ps1' {
  BeforeEach {
    $script:app = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force (Join-Path $script:app 'scripts') | Out-Null
    $script:reg = Join-Path $script:app 'scripts\register-mcp.ps1'
    Copy-Item (Join-Path $scripts 'register-mcp.ps1') $script:reg
    $script:release = Join-Path $script:app 'build\windows\x64\runner\Release\noted_mcp.exe'
    $script:held = Join-Path $script:app 'build\noted_mcp.new.exe'
    $script:local = Join-Path $script:app 'local'
  }

  function Run-Register([hashtable]$More = @{}) {
    # No Claude Code and no desktop file (a fake claude is passed anyway).
    $p = @{ SkipCode = $true; SkipDesktop = $true } + (Get-RegisterTargets $script:app)
    foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
    (Invoke-ScratchScript $script:reg $p $script:app | Out-String -Width 4000)
  }

  It 'warns with -NoCopy that the build-output exe is registered in place' {
    New-Exe $script:release 'exe'
    $out = Run-Register @{ NoCopy = $true }
    $out | Should Match '-NoCopy: .* is registered in place'
    $out | Should Match 'blocks rebuilding'
    $out | Should Match 'replace'
    Test-Path (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be $false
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
    New-Exe $script:release 'exe'
    $out = Run-Register
    $out | Should Not Match '-NoCopy'
    $out | Should Match 'Copied noted_mcp.exe'
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    Read-Text $dest | Should Be 'exe'
    Get-PrintedCommand $out | Should Be $dest
  }

  It 'registers the exe beside the script, not a newer fallback' {
    $beside = Join-Path $script:app 'scripts\noted_mcp.exe'
    New-Exe $beside 'beside'
    New-Exe $script:held 'fallback'
    (Get-Item $beside).LastWriteTime = (Get-Date).AddHours(-2)
    (Get-Item $script:held).LastWriteTime = (Get-Date).AddHours(-1)
    $out = Run-Register @{ NoCopy = $true }
    Get-PrintedCommand $out | Should Be $beside
  }

  It 'takes the newer held-fallback exe over the release exe' {
    New-Exe $script:release 'release'
    New-Exe $script:held 'fallback'
    (Get-Item $script:release).LastWriteTime = (Get-Date).AddHours(-2)
    (Get-Item $script:held).LastWriteTime = (Get-Date).AddHours(-1)
    Run-Register @{ NoCopy = $true } | Should Match 'noted_mcp\.new\.exe'
  }

  It 'keeps the release exe when it is newer than the fallback' {
    New-Exe $script:release 'release'
    New-Exe $script:held 'fallback'
    (Get-Item $script:held).LastWriteTime = (Get-Date).AddHours(-2)
    (Get-Item $script:release).LastWriteTime = (Get-Date).AddHours(-1)
    Run-Register @{ NoCopy = $true } | Should Not Match 'noted_mcp\.new\.exe'
  }

  It 'uses the fallback when there is no release exe' {
    New-Exe $script:held 'fallback'
    Run-Register @{ NoCopy = $true } | Should Match 'noted_mcp\.new\.exe'
  }

  It 'registers the held copy path and keeps it when a process holds the copy' {
    New-Exe $script:release 'new'
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-Exe $dest 'old'
    $h = Hold $dest
    try { $out = Run-Register } finally { $h.Dispose() }
    $out | Should Match 'NOT refreshed because a process holds it'
    Read-Text $dest | Should Be 'old'
    Get-PrintedCommand $out | Should Be $dest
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
    $script:roam = Join-Path $script:app 'roaming'
    $script:local = Join-Path $script:app 'local'
    New-Item -ItemType Directory -Force $script:roam, $script:local | Out-Null
    $script:fakeClaude = New-FakeClaude (Join-Path $script:app 'fakebin')
    $script:claudeLog = Join-Path $script:app 'fakebin\claude.log'
    $script:claudeCfg = Join-Path $script:app 'claudecfg'
    $script:exe = Join-Path $script:app 'noted_mcp.exe'
    New-Exe $script:exe 'exe'
    $script:pkgDir = Join-Path $script:local 'Packages\Claude_abc123\LocalCache\Roaming\Claude'
    $script:pkgCfg = Join-Path $script:pkgDir 'claude_desktop_config.json'
    $script:realDir = Join-Path $script:roam 'Claude'
    $script:realCfg = Join-Path $script:realDir 'claude_desktop_config.json'
  }
  function Run-Desktop([hashtable]$More = @{}) {
    $p = @{ Exe = $script:exe; NoCopy = $true; SkipCode = $true; AppData = $script:roam; LocalAppData = $script:local; ClaudeCommand = $script:fakeClaude; ClaudeConfigDir = $script:claudeCfg }
    foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
    (Invoke-ScratchScript $script:reg $p $script:app | Out-String -Width 4000)
  }
  function Get-DesktopParams {
    @{ Exe = $script:exe; NoCopy = $true; SkipCode = $true; AppData = $script:roam; LocalAppData = $script:local; ClaudeCommand = $script:fakeClaude; ClaudeConfigDir = $script:claudeCfg }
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
    Import-ScriptFunction $script:reg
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

  It 'is not a packaged process here' {
    Import-ScriptFunction $script:reg
    Test-PackagedProcess | Should Be $false
  }

  It 'reads the packaged-process answer of Windows: 15700 is not packaged, anything else is' {
    Import-ScriptFunction $script:reg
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
    $script:app = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $s =Join-Path $script:app 'scripts'
    New-Item -ItemType Directory -Force $s | Out-Null
    Copy-Item (Join-Path $scripts 'package-windows.ps1') $s
    Set-Content (Join-Path $s 'install-shortcuts.ps1') '# fake'
    Set-Content (Join-Path $s 'register-mcp.ps1') '# fake'
    Set-Content (Join-Path $script:app 'pubspec.yaml') 'version: 1.2.3'
    $script:pkg = Join-Path $s 'package-windows.ps1'
    $script:release = Join-Path $script:app 'build\windows\x64\runner\Release'
    New-Exe (Join-Path $script:release 'noted.exe') 'app'
    $script:local = Join-Path $script:app 'local'
    $global:FakeDartArgs = $null
    $global:FakeDartContent = 'compiled'
    function global:git { 'abc1234' }
    # Visible to the script run below (PowerShell scopes are dynamic).
    function global:flutter { throw 'flutter must not run in tests' }
    function global:dart {
      $global:FakeDartArgs = $args
      $out = $args[$args.IndexOf('-o') + 1]
      New-Item -ItemType Directory -Force (Split-Path -Parent $out) | Out-Null
      [IO.File]::WriteAllText($out, $global:FakeDartContent)
      $global:LASTEXITCODE = 0
    }
  }
  function Run-Pkg([hashtable]$More = @{}) {
    Invoke-ScratchScript $script:pkg ($More + @{ LocalAppData = $script:local }) $script:app
  }
  AfterEach {
    # The fakes this Describe defines.
    Remove-Item function:\dart, function:\flutter, function:\git -Force -ErrorAction SilentlyContinue
    Remove-Variable FakeDartArgs, FakeDartContent, GitCalls, FlutterCwd, FakeRepoRoot -Scope Global -ErrorAction SilentlyContinue
  }

  It 'builds the zip and refreshes the copy' {
    Run-Pkg @{ SkipBuild = $true } | Out-Null
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
    Read-Text (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be 'compiled'
  }

  It 'keeps a held copy and still builds the zip' {
    $dest = Join-Path $script:local 'Noted\mcp\noted_mcp.exe'
    New-Exe $dest 'old'
    $h = Hold $dest
    try { $out = (Run-Pkg @{ SkipBuild = $true } | Out-String -Width 4000) } finally { $h.Dispose() }
    $out | Should Match 'NOT refreshed because a process holds it'
    Read-Text $dest | Should Be 'old'
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'still builds the zip when the copy cannot be made' {
    # LOCALAPPDATA is a file, so the folder cannot be created.
    Set-Content $script:local 'not a folder'
    Run-Pkg @{ SkipBuild = $true } | Out-Null
    Test-Path (Join-Path $script:app 'build\Noted-windows-x64.zip') | Should Be $true
  }

  It 'compiles to noted_mcp.new.exe when a process holds the release exe' {
    $rel = Join-Path $script:release 'noted_mcp.exe'
    New-Exe $rel 'running'
    $global:FakeDartContent = 'fresh'
    $h = Hold $rel
    try { Run-Pkg @{ SkipBuild = $true } | Out-Null } finally { $h.Dispose() }
    $global:FakeDartArgs[$global:FakeDartArgs.IndexOf('-o') + 1] | Should Be (Join-Path $script:app 'build\noted_mcp.new.exe')
    Read-Text $rel | Should Be 'running'
    Read-Text (Join-Path $script:app 'build\package\Noted\noted_mcp.exe') | Should Be 'fresh'
    Read-Text (Join-Path $script:local 'Noted\mcp\noted_mcp.exe') | Should Be 'fresh'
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
    $exe = Join-Path $script:release 'noted.exe'
    $h = Hold $exe
    try { Run-Pkg | Out-Null } finally { $h.Dispose() }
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
      @{ n = 'Update-McpCopy -Source only'; c = 'Update-McpCopy -Source $src' },
      @{ n = 'Update-McpCopy with no root'; c = 'Update-McpCopy $src' },
      @{ n = 'Update-McpCopy given the real LOCALAPPDATA'; c = 'Update-McpCopy $src $env:LOCALAPPDATA' },
      @{ n = 'Write-DesktopConfig by path only'; c = 'Write-DesktopConfig -Path $p' },
      @{ n = 'a splatted Update-McpCopy'; c = 'Update-McpCopy @args' },
      @{ n = 'a file that does not parse'; c = 'Update-McpCopy $src (' })) {
    It "flags $($case.n)" {
      @(Get-Launches $case.c).Count | Should BeGreaterThan 0
    }
  }

  foreach ($case in @(
      @{ n = 'Invoke-ScratchScript'; c = 'Invoke-ScratchScript $script:reg @{} $x' },
      @{ n = 'Invoke-ScratchPowerShell'; c = 'Invoke-ScratchPowerShell $s @() $x' },
      @{ n = 'Import-ScriptFunction'; c = 'Import-ScriptFunction $script:reg ''Update-McpCopy''' },
      @{ n = 'Update-McpCopy with a root'; c = 'Update-McpCopy $src $root' },
      @{ n = 'Update-McpCopy by name, in any order'; c = 'Update-McpCopy -Root $r -Source $s' },
      @{ n = 'Update-McpCopy with a named and a positional argument'; c = 'Update-McpCopy $s -Root $r' },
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

Describe 'the imported script functions' {
  It 'are removed again, so a later call cannot reach a script default such as the real LOCALAPPDATA' {
    Remove-ImportedScriptFunction
    @($global:NotedImported).Count | Should Be 0
    Get-Command Update-McpCopy -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    Get-Command Write-DesktopConfig -ErrorAction SilentlyContinue | Should BeNullOrEmpty
  }
}