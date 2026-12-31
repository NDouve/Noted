# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Tests update-keys.ps1 with a stand-in gh, a stand-in for DPAPI and throwaway
  keys made by the real signing tool. Nothing leaves a scratch folder.

.DESCRIPTION
  The script is copied into a fake app folder, so the real update_keys.dart is
  never written. gh is a fake first on PATH.

  Run: pwsh app/scripts/test/update-keys.tests.ps1 [-Tool <update_sign>]
#>
param(
  [string]$Tool,
  [string]$Script = (Join-Path (Split-Path -Parent $PSScriptRoot) 'update-keys.ps1')
)

$ErrorActionPreference = 'Stop'
$onWindows = $env:OS -eq 'Windows_NT'
$app = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$work = Join-Path ([IO.Path]::GetTempPath()) ('update-keys-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path "$work/bin")
$pwshExe = (Get-Process -Id $PID).Path
$pathBefore = $env:PATH
$script:failed = 0
# Windows PowerShell would put a byte order mark before what is piped to a program.
$OutputEncoding = New-Object Text.ASCIIEncoding
if ($onWindows) { [Console]::InputEncoding = New-Object Text.UTF8Encoding($false) }

function Check([string]$Name, [bool]$Good, [string]$Detail = '') {
  if ($Good) { Write-Host "ok   $Name" }
  else { Write-Host "FAIL $Name"; if ($Detail) { Write-Host $Detail }; $script:failed++ }
}

# An executable that runs a PowerShell script.
function New-Program([string]$Name, [string]$Body) {
  [IO.File]::WriteAllText("$work/bin/$Name.ps1", $Body)
  if ($onWindows) {
    [IO.File]::WriteAllText("$work/bin/$Name.cmd", "@`"$pwshExe`" -NoProfile -File `"%~dp0$Name.ps1`" %*`r`n")
    "$work/bin/$Name.cmd"
  } else {
    [IO.File]::WriteAllText("$work/bin/$Name", "#!/bin/sh`nexec '$pwshExe' -NoProfile -File `"`$(dirname `"`$0`")/$Name.ps1`" `"`$@`"`n")
    & chmod +x "$work/bin/$Name"
    "$work/bin/$Name"
  }
}

# gh: answers from files in $env:FAKE_GH, and keeps the bytes a secret got. A
# failing "secret set" echoes them, as a program that leaks would.
[void](New-Program 'gh' @'
$dir = $env:FAKE_GH
Add-Content "$dir/calls" ($args -join ' ')
if ($args[0] -eq 'api') {
  $file = switch -Regex ($args[1]) {
    '/deployment-branch-policies$' { 'policies' }
    '/secrets$' { 'secrets' }
    '/environments/release-signing$' { 'environment' }
    default { 'none' }
  }
  if (-not (Test-Path "$dir/$file")) { [Console]::Error.WriteLine('HTTP 404'); exit 1 }
  Get-Content -Raw "$dir/$file"
  exit 0
}
if ($args[0] -eq 'secret' -and $args[1] -eq 'set') {
  $bytes = New-Object IO.MemoryStream
  [Console]::OpenStandardInput().CopyTo($bytes)
  [IO.File]::WriteAllBytes("$dir/stdin", $bytes.ToArray())
  if (Test-Path "$dir/set-fails") {
    [Console]::Error.WriteLine([Text.Encoding]::UTF8.GetString($bytes.ToArray()))
    [Console]::Out.WriteLine([Text.Encoding]::UTF8.GetString($bytes.ToArray()))
    exit 1
  }
  exit 0
}
exit 9
'@)

if (-not $Tool) {
  $Tool = "$work/update_sign.exe"
  & dart compile exe "$app/tool/update_sign.dart" -o $Tool | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'update_sign did not compile' }
}

$placeholderFile = [IO.File]::ReadAllText("$app/lib/src/update/update_keys.dart") -replace "(updateKey\w+ = )'[^']*'", "`$1'PLACEHOLDER'"

# A fake app folder and a fake GitHub where all is as it should be.
function New-Case {
  $script:case = "$work/case-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
  foreach ($d in 'app/scripts', 'app/lib/src/update', 'gh', 'seen', 'keys') {
    [void](New-Item -ItemType Directory -Force -Path "$case/$d")
  }
  Copy-Item -LiteralPath $Script -Destination "$case/app/scripts/update-keys.ps1"
  $script:keys = "$case/app/lib/src/update/update_keys.dart"
  [IO.File]::WriteAllText($keys, $placeholderFile)
  $script:spare = "$case/keys/spare.key"
  Set-Content "$case/gh/environment" '{"name":"release-signing","deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}'
  Set-Content "$case/gh/policies" '{"total_count":1,"branch_policies":[{"name":"main","type":"branch"}]}'
  Set-Content "$case/gh/secrets" '{"total_count":0,"secrets":[]}'
}

# Runs the script in its own process. The stand-in for DPAPI flips every byte,
# and notes the spare's text so that the output can be searched for it.
function Invoke-Keys([string]$Spare = $script:spare, [string]$With = $Tool, [string]$Unprotect = '', [switch]$Real) {
  if (-not $Unprotect) { $Unprotect = ', [byte[]]($Bytes | ForEach-Object { $_ -bxor 0x5A })' }
  $standIn = @"
function Protect-SpareKey([byte[]]`$Bytes) {
  [IO.File]::WriteAllBytes('$case/seen/spare', `$Bytes)
  , [byte[]](`$Bytes | ForEach-Object { `$_ -bxor 0x5A })
}
function Unprotect-SpareKey([byte[]]`$Bytes) { $Unprotect }
"@
  if ($Real) { $standIn = '' }
  $command = @"
$standIn
[Console]::InputEncoding = [Text.Encoding]::UTF8
`$VerbosePreference = 'Continue'; `$DebugPreference = 'Continue'
& '$case/app/scripts/update-keys.ps1' -SparePath '$Spare' -Tool '$With'
exit `$LASTEXITCODE
"@
  $env:FAKE_GH = "$case/gh"
  $env:PATH = "$work/bin$([IO.Path]::PathSeparator)$pathBefore"
  try {
    $out = & $pwshExe -NoProfile -NonInteractive -Command $command *>&1 | Out-String -Width 4000
    $script:code = $LASTEXITCODE
  } finally {
    $env:PATH = $pathBefore
  }
  $script:out = $out
}

function Read-Ascii([string]$Path) { [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path)) }

# No private key this case made is in the output, or readable in its folders.
function Test-NoPrivateKey([string]$Name) {
  $private = @()
  foreach ($f in "$case/gh/stdin", "$case/seen/spare") { if (Test-Path $f) { $private += Read-Ascii $f } }
  $places = @($out) + @(Get-ChildItem "$case/app", "$case/keys" -Recurse -File | ForEach-Object { Read-Ascii $_.FullName })
  $found = @($private | Where-Object { $p = $_; @($places | Where-Object { $_.Contains($p) }).Count })
  Check "${Name}: no private key shown" ($found.Count -eq 0)
}

# Refused: exit 1 with the text, no secret set, the keys file as it was.
function Test-Refused([string]$Name, [string]$Text) {
  $before = if (Test-Path $keys) { [IO.File]::ReadAllText($keys) } else { '' }
  Invoke-Keys @args
  $after = if (Test-Path $keys) { [IO.File]::ReadAllText($keys) } else { '' }
  Check $Name ($code -eq 1 -and $out.Contains($Text)) "exit ${code}: $out"
  Check "${Name}: no secret, no keys written" (-not (Test-Path "$case/gh/stdin") -and $before -ceq $after)
}

# A good run.
New-Case
Invoke-Keys
Check 'a good run succeeds' ($code -eq 0) "exit ${code}: $out"
$sent = if (Test-Path "$case/gh/stdin") { [IO.File]::ReadAllBytes("$case/gh/stdin") } else { [byte[]]@() }
$sentText = [Text.Encoding]::ASCII.GetString($sent)
Check 'gh gets the bare key: no mark, no line end' ($sent.Length -eq 44 -and $sentText -cmatch '^[A-Za-z0-9+/]{43}=$') "$($sent.Length) bytes"
$written = [IO.File]::ReadAllText($keys)
$public = [regex]::Matches($written, "updateKey\w+ = '([^']*)'") | ForEach-Object { $_.Groups[1].Value }
Check 'two different public keys are written' (@($public).Count -eq 2 -and $public[0] -cmatch '^[A-Za-z0-9+/]{43}=$' -and $public[0] -cne $public[1])
Check 'nothing else in the keys file changes' (($written -replace "(updateKey\w+ = )'[^']*'", "`$1'PLACEHOLDER'") -ceq $placeholderFile)
Check 'the secret belongs to the key in use' (($sentText | & $Tool public) -ceq $public[0])
$plain = if (Test-Path $spare) { [Text.Encoding]::ASCII.GetString([byte[]]([IO.File]::ReadAllBytes($spare) | ForEach-Object { $_ -bxor 0x5A })) } else { '' }
Check 'the spare file is protected and belongs to the spare key' ($plain -and ($plain | & $Tool public) -ceq $public[1] -and -not (Read-Ascii $spare).Contains($plain))
Check 'the secret goes to the environment' ((Get-Content "$case/gh/calls") -ccontains 'secret set UPDATE_SIGNING_KEY --env release-signing --repo NDouve/noted')
Check 'the public keys are printed' ($out.Contains($public[0]) -and $out.Contains($public[1]))
Test-NoPrivateKey 'a good run'

# The same with Windows' own protection.
if ($onWindows) {
  New-Case
  Invoke-Keys -Real
  Check 'a good run with DPAPI succeeds' ($code -eq 0) "exit ${code}: $out"
  Add-Type -AssemblyName System.Security
  $plain = if (Test-Path $spare) {
    [Text.Encoding]::ASCII.GetString([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($spare), $null, 'CurrentUser'))
  } else { '' }
  $public = [regex]::Matches([IO.File]::ReadAllText($keys), "updateKey\w+ = '([^']*)'") | ForEach-Object { $_.Groups[1].Value }
  Check 'DPAPI opens the spare, and it belongs to the spare key' ($plain -and ($plain | & $Tool public) -ceq $public[1])
  Check 'the spare is not readable in its file' ($plain -and -not (Read-Ascii $spare).Contains($plain))
  $plain = $null
}

# What refuses.
New-Case
[IO.File]::WriteAllText($keys, ($placeholderFile -replace "(updateKeyInUse = )'PLACEHOLDER'", "`$1'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='"))
Test-Refused 'a real key in use already' 'holds keys already'
New-Case
[IO.File]::WriteAllText($keys, ($placeholderFile -replace "(updateKeySpare = )'PLACEHOLDER'", "`$1'AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI='"))
Test-Refused 'a real spare key already' 'holds keys already'
New-Case
Add-Content $keys "const String more = 'x';"
Test-Refused 'another keys file' 'exactly the two key lines'

New-Case
Set-Content $spare 'mine'
Test-Refused 'the spare path exists' 'exists already'
Check 'the existing file is kept' ((Get-Content -Raw $spare).Trim() -ceq 'mine')
New-Case
[void](New-Item -ItemType Directory "$case/repo/.git", "$case/repo/deep")
Test-Refused 'the spare inside a Git repository' 'inside a Git repository' -Spare "$case/repo/deep/spare.key"
Check 'no spare in the repository' (-not (Test-Path "$case/repo/deep/spare.key"))
New-Case
[void](New-Item -ItemType Directory "$case/tree")
Set-Content "$case/tree/.git" 'gitdir: elsewhere'
Test-Refused 'the spare inside a worktree' 'inside a Git repository' -Spare "$case/tree/spare.key"
New-Case
[void](New-Item -ItemType Directory "$case/repo/.git", "$case/repo/deep")
$link = if ($onWindows) { 'Junction' } else { 'SymbolicLink' }
[void](New-Item -ItemType $link -Path "$case/shortcut" -Target "$case/repo/deep")
Test-Refused 'the spare through a link' 'through a link' -Spare "$case/shortcut/spare.key"
New-Case
Test-Refused 'the spare folder is missing' "the spare's folder does not exist" -Spare "$case/nowhere/spare.key"

New-Case
Remove-Item "$case/gh/environment"
Test-Refused 'no environment' 'was not found'
foreach ($bad in @(
    @('any branch may use it', 'environment', '{"deployment_branch_policy":null}'),
    @('protected branches may use it', 'environment', '{"deployment_branch_policy":{"protected_branches":true,"custom_branch_policies":false}}'),
    @('a second branch', 'policies', '{"branch_policies":[{"name":"main","type":"branch"},{"name":"run/*","type":"branch"}]}'),
    @('another branch only', 'policies', '{"branch_policies":[{"name":"*","type":"branch"}]}'),
    @('a tag named main', 'policies', '{"branch_policies":[{"name":"main","type":"tag"}]}'),
    @('no branch rule', 'policies', '{"branch_policies":[]}'))) {
  New-Case
  Set-Content "$case/gh/$($bad[1])" $bad[2]
  Test-Refused $bad[0] 'open to more than main'
}
New-Case
Set-Content "$case/gh/secrets" '{"total_count":1,"secrets":[{"name":"UPDATE_SIGNING_KEY"}]}'
Test-Refused 'the secret is there already' 'already holds UPDATE_SIGNING_KEY'

# A signing tool whose public keys don't belong to its private ones, and one
# that fails: neither stores anything.
$liar = New-Program 'liar' @'
$a = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
$b = 'AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI='
if ($args[0] -eq 'keygen') { $a; $b } else { [void][Console]::In.ReadToEnd(); $a }
'@
New-Case
Test-Refused 'a public key of another pair' 'does not belong' -With $liar
Check 'a public key of another pair: no spare' (-not (Test-Path $spare))

New-Case
Test-Refused 'the spare reads back wrong' 'read back from its file' -Unprotect ', [byte[]](1, 2, 3)'
Check 'the spare reads back wrong: no spare left' (-not (Test-Path $spare))
Test-NoPrivateKey 'the spare reads back wrong'

New-Case
Set-Content "$case/gh/set-fails" ''
Invoke-Keys
Check 'gh cannot store the secret' ($code -eq 1 -and $out.Contains('could not store the secret')) "exit ${code}: $out"
Check 'gh cannot store the secret: no spare, placeholders kept' (-not (Test-Path $spare) -and [IO.File]::ReadAllText($keys) -ceq $placeholderFile)
Test-NoPrivateKey 'gh cannot store the secret'

# The stand-in for DPAPI runs between the reading and the writing of the keys
# file, so it can put a folder where the file was.
New-Case
Invoke-Keys -Unprotect "Remove-Item '$keys'; [void](New-Item -ItemType Directory '$keys'); , [byte[]](`$Bytes | ForEach-Object { `$_ -bxor 0x5A })"
Check 'the keys file cannot be written' ($code -eq 1 -and $out.Contains('by hand') -and $out.Contains('Public key in use:') -and (Test-Path $spare)) "exit ${code}: $out"
Test-NoPrivateKey 'the keys file cannot be written'

# Without -Tool the script compiles it: a stand-in dart, first on PATH.
[void](New-Program 'dart' @'
if ($env:FAKE_DART_FAILS) { exit 1 }
Copy-Item -LiteralPath $env:FAKE_DART_TOOL -Destination $args[-1]
if ($env:OS -ne 'Windows_NT') { & chmod +x $args[-1] }
'@)
$env:FAKE_DART_TOOL = $Tool
New-Case
Invoke-Keys -With ''
Check 'the tool is compiled when none is given' ($code -eq 0) "exit ${code}: $out"
New-Case
$env:FAKE_DART_FAILS = '1'
Test-Refused 'the tool does not compile' 'did not compile' -With ''
$env:FAKE_DART_FAILS = ''

Remove-Item -LiteralPath $work -Recurse -Force
if ($script:failed) { Write-Host "$($script:failed) failed."; exit 1 }
Write-Host 'All passed.'
# Not the exit code of the last program run, which had to fail.
exit 0
