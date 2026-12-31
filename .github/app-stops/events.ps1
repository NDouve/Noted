# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# The Application log's events since $Since that can say what ended the app.
param([Parameter(Mandatory)][datetime]$Since)
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since } -ErrorAction SilentlyContinue |
  Where-Object { $_.ProviderName -match 'Application Error|Application Hang|Windows Error Reporting|RestartManager|ProcessExitMonitor|MsiInstaller' } |
  Sort-Object TimeCreated |
  ForEach-Object { '{0:HH:mm:ss.fff} {1} {2}: {3}' -f $_.TimeCreated.ToUniversalTime(), $_.ProviderName, $_.Id, (("$($_.Message)" -replace '\s+', ' ')) }
