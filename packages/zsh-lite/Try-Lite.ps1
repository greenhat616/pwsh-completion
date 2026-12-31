#requires -Version 7.6
[CmdletBinding()]
param([string[]]$CommandName=@('base64'),[switch]$List,[switch]$Lazy,[hashtable]$Prepared,[string]$Rules="$PSScriptRoot\dist\rules.json")
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot\ZshLite.psm1" -Global
Import-ZshLiteData -Path $Rules -Prepared $Prepared
if ($List) { Get-ZshLiteCommand;return }
Enable-ZshLite -CommandName $CommandName -Lazy:$Lazy
