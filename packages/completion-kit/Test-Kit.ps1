#requires -Version 7.6
param([string]$Root = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
& "$Root\Try-PowerShell.ps1" -ManualOnly -HelpText @{ trialcli = '  --format   Set output format' }
function Assert-Option([string]$Option) {
    $line = 'trialcli --f'
    $matches = (TabExpansion2 $line $line.Length).CompletionMatches
    if ($matches.CompletionText -cnotcontains $Option) { throw "Manual completion failed for $Option" }
}
Assert-Option '--format'
Add-CompletionHelp trialcli -Text '  --force   Force refresh'
Assert-Option '--force'
