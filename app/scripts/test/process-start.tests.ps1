# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (written for Pester 3.4) as a source check: no script in
  app\scripts or app\scripts\test starts a program except through
  Start-CheckedProcess (mcp-install.ps1), which refuses a file that is not a
  program image for this machine and sets the error mode, so that a failed
  start is an error and never a Windows dialog.

.DESCRIPTION
  Nothing is started here: the scripts are parsed, not run. A start the
  launcher cannot cover is listed in $allowed below with the reason, by file
  and by the text of the command's first word, so a new one fails this test
  until someone reads it and adds it.

  Run: Invoke-Pester app\scripts\test\process-start.tests.ps1
#>
$scripts = Split-Path -Parent $PSScriptRoot

# What each file may start without Start-CheckedProcess, by the text of the
# first word of the command (or 'Start-Process explorer.exe'), or of the whole
# call for a .Start().
$allowed = @{
  # Scriptblocks the installer calls (a test hook, a retry body, the source finder).
  'mcp-install.ps1'           = @('$hook')
  # The user's own `claude` command (a fake .cmd in every test).
  # (and a test hook).
  'register-mcp.ps1'          = @('$ClaudeCommand', '$hook')
  # Scriptblocks that answer about a parameter.
  'run-integration-tests.ps1' = @('$isAndroid', '$refuseAndroid')
  # Windows' own tools, never a Noted or test file.
  'install-shortcuts.ps1'     = @('"$env:SystemRoot\System32\ie4uinit.exe"', 'Start-Process explorer.exe')
  # The Inno Setup compiler, 32-bit, so Start-CheckedProcess refuses it:
  # Invoke-WithoutDialogs checks the image and sets the error mode (and is the
  # one caller of the scriptblock).
  'build-installer.ps1'       = @('$iscc', '$Body')
  # Setup and Uninstall are 32-bit too, started by one function through the
  # same wrapper; that, the scriptblocks of a test row and of the waits, and
  # the local web server that stands in for GitHub.
  'installer.runner.ps1'      = @('Start-Process -FilePath $Path -ArgumentList $Arguments -WorkingDirectory $Folder -NoNewWindow -PassThru', '$Body', '$Condition', '$Want', '$listener.Start()')
  # package-windows.ps1 or a copy of it, in process: it refuses before it starts anything.
  'build-installer.smoke.ps1' = @('$package')
  # The maintainer's gh and dart, and the signing tool, which get a key on
  # stdin as exact bytes. The maintainer runs it by hand.
  'update-keys.ps1'           = @('[Diagnostics.Process]::Start($info)', '$dart[0].Source')
  # PowerShell itself with that script, and the signing tool built for the test.
  'update-keys.smoke.ps1'     = @('$pwshExe', '$Tool')
  # The scripts under test (in process), powershell.exe, the .NET compiler,
  # and a scriptblock.
  'ScratchGuard.ps1'          = @('$Script', '$ps', '$csc', '$safe', '$Query', '([scriptblock]::Create($text))')
}
# The one place the .NET process start may be.
$launcher = @{ File = 'mcp-install.ps1'; Function = 'Start-CheckedProcess' }

# Returns one line per process start in $Text that is not routed through the
# launcher. $File is the file's name (for the allow-list).
function Get-UnroutedStart([string]$Text, [string]$File) {
  $errors = $null
  $ast = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errors)
  if ($errors -and @($errors).Count -gt 0) { return @("line $(@($errors)[0].Extent.StartLineNumber): does not parse") }
  $ok = @($allowed[$File])
  $found = @()
  function Get-Enclosing($node) {
    for ($n = $node.Parent; $n; $n = $n.Parent) {
      if ($n -is [Management.Automation.Language.FunctionDefinitionAst]) { return $n.Name }
    }
  }
  foreach ($c in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
    $line = $c.Extent.StartLineNumber
    $first = $c.CommandElements[0]
    $name = $c.GetCommandName()
    $word = $first.Extent.Text
    $lower = if ($name) { $name.ToLowerInvariant() } else { $null }
    $starts = 'start-process', 'saps', 'start', 'start-job', 'sajb', 'start-threadjob', 'invoke-item', 'ii'
    if ($lower -and $starts -contains $lower) {
      $text = ($c.Extent.Text -split "`r?`n")[0].Trim()
      if ($ok -notcontains $text) { $found += "line ${line}: $text" }
      continue
    }
    if ($c.InvocationOperator -eq 'Ampersand') {
      $plain = $first -is [Management.Automation.Language.StringConstantExpressionAst] -and $first.StringConstantType -eq 'BareWord'
      if ($plain -and $name -notmatch '\.(exe|com|bat|cmd)$' -and $name -notmatch '[\\/]') { continue }
      if ($ok -notcontains $word) { $found += "line ${line}: & $word" }
      continue
    }
    if ($name -and ($name -match '\.(exe|com)$' -or $name -match '[\\/]') -and $ok -notcontains $word) { $found += "line ${line}: $word runs a program directly" }
  }
  foreach ($m in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
    $member = "$($m.Member.Extent.Text)".Trim("'", '"').ToLowerInvariant()
    if ($member -ne 'start') { continue }
    $inLauncher = ($File -eq $launcher.File) -and ((Get-Enclosing $m) -eq $launcher.Function)
    if (-not $inLauncher -and $ok -notcontains $m.Extent.Text) { $found += "line $($m.Extent.StartLineNumber): $($m.Extent.Text) starts a process" }
  }
  foreach ($o in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
    if ($o.GetCommandName() -eq 'New-Object' -and $o.Extent.Text -match '(?i)diagnostics\.process\b(?!startinfo)') {
      $found += "line $($o.Extent.StartLineNumber): New-Object of a process"
    }
  }
  $found | Select-Object -Unique
}

Describe 'the checker for process starts' {
  foreach ($case in @(
      @{ n = 'Start-Process'; c = 'Start-Process notepad' },
      @{ n = 'saps'; c = 'saps x.exe' },
      @{ n = '[Diagnostics.Process]::Start'; c = '[Diagnostics.Process]::Start($psi)' },
      @{ n = '[System.Diagnostics.Process]::Start'; c = '$p = [System.Diagnostics.Process]::Start($psi)' },
      @{ n = 'a process object started'; c = '$p = New-Object Diagnostics.Process; $p.Start()' },
      @{ n = '& on a variable'; c = '& $exe --version' },
      @{ n = '& on a quoted path'; c = '& "$dir\noted_mcp.exe" --version' },
      @{ n = '& on a Join-Path'; c = '& (Join-Path $dir ''x.exe'') -a' },
      @{ n = 'an exe by bare name'; c = 'noted_mcp.exe --version' },
      @{ n = 'an exe by path'; c = '.\noted_mcp.exe' },
      @{ n = '& on a bare .exe name'; c = '& noted_mcp.exe' })) {
    It "flags $($case.n)" {
      @(Get-UnroutedStart $case.c 'x.ps1').Count | Should BeGreaterThan 0
    }
  }
  foreach ($case in @(
      @{ n = 'Start-CheckedProcess'; c = '$p = Start-CheckedProcess $psi' },
      @{ n = 'a toolchain command by bare name'; c = 'flutter test; git status; & dart --version' },
      @{ n = 'a function call'; c = 'Get-McpServerVersion $exe $dir 5' },
      @{ n = 'creating a ProcessStartInfo'; c = '$psi = New-Object Diagnostics.ProcessStartInfo' },
      @{ n = 'a dot-source'; c = '. (Join-Path $PSScriptRoot ''mcp-install.ps1'')' })) {
    It "accepts $($case.n)" {
      @(Get-UnroutedStart $case.c 'x.ps1') -join '; ' | Should BeNullOrEmpty
    }
  }
  It 'accepts the .NET start inside Start-CheckedProcess in mcp-install.ps1, and nowhere else' {
    $t = 'function Start-CheckedProcess([Diagnostics.ProcessStartInfo]$Psi) { [Diagnostics.Process]::Start($Psi) }'
    @(Get-UnroutedStart $t 'mcp-install.ps1').Count | Should Be 0
    @(Get-UnroutedStart $t 'other.ps1').Count | Should BeGreaterThan 0
    @(Get-UnroutedStart ($t.Replace('Start-CheckedProcess', 'Start-Other')) 'mcp-install.ps1').Count | Should BeGreaterThan 0
  }
}

Describe 'every process start in app\scripts and app\scripts\test goes through Start-CheckedProcess' {
  $files = @(Get-ChildItem -LiteralPath $scripts -Filter '*.ps1') + @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1')
  It 'finds the scripts' {
    $files.Count | Should BeGreaterThan 8
  }
  foreach ($f in $files) {
    It "starts nothing unchecked in $($f.Name)" {
      $text = [IO.File]::ReadAllText($f.FullName)
      @(Get-UnroutedStart $text $f.Name) -join "`n" | Should BeNullOrEmpty
    }
  }
}
