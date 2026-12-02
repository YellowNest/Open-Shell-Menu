# Writes a read-only Explorer module inventory as JSON to stdout.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
. "$PSScriptRoot/module-inventory.ps1"
Get-ShellDoctorExplorerModuleSnapshot | ConvertTo-Json -Depth 6
