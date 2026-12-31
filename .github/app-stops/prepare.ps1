# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# On a throwaway runner only: Windows keeps a small dump of a crash of
# noted.exe and reports every end of it (who ended it, with what code), and
# the two C# programs beside this script are compiled into $Out.
param([Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Only for a GitHub runner: it changes machine-wide registry keys.' }
New-Item -ItemType Directory -Force $Out, "$Out\dumps" | Out-Null
$wer = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\noted.exe'
New-Item -Force $wer | Out-Null
Set-ItemProperty $wer DumpFolder "$Out\dumps" -Type ExpandString
Set-ItemProperty $wer DumpType 1 -Type DWord
Set-ItemProperty $wer DumpCount 20 -Type DWord
$ifeo = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\noted.exe'
New-Item -Force $ifeo | Out-Null
Set-ItemProperty $ifeo GlobalFlag 0x200 -Type DWord
$spe = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SilentProcessExit\noted.exe'
New-Item -Force $spe | Out-Null
# 4: an event in the Application log, no dump.
Set-ItemProperty $spe ReportingMode 4 -Type DWord
$fw = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
& "$fw\csc.exe" /nologo /platform:x64 "/out:$Out\Monkey.exe" "/r:$fw\WPF\UIAutomationClient.dll" "/r:$fw\WPF\UIAutomationTypes.dll" "/r:$fw\WPF\WindowsBase.dll" "$PSScriptRoot\Monkey.cs"
if ($LASTEXITCODE) { throw 'Monkey.cs' }
& "$fw\csc.exe" /nologo /platform:x64 "/out:$Out\Watch.exe" "$PSScriptRoot\Watch.cs"
if ($LASTEXITCODE) { throw 'Watch.cs' }
& "$fw\csc.exe" /nologo /platform:x64 "/out:$Out\Inject.exe" "/r:$fw\System.Management.dll" "$PSScriptRoot\Inject.cs"
if ($LASTEXITCODE) { throw 'Inject.cs' }
