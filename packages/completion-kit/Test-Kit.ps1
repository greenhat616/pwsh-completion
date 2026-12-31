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

# The runtime check must catch missing PTY support before launching MSYS2.
$kitDir = Join-Path $Root 'lib'
. "$kitDir\CompletionDiscovery.ps1"
$fixture = [IO.Directory]::CreateTempSubdirectory('kit-runtime-')
try {
    $zshDir = $fixture.FullName
    $helper = 'usr\bin\cygwin-console-helper.exe'
    foreach ($file in $zshRequired) {
        $path = Join-Path $zshDir $file
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        if ($file -ne $helper) { [IO.File]::WriteAllText($path, '') }
    }
    if ((Test-TrialZshRuntime) -or $discovery.ZshMissing.Count -ne 1 -or $discovery.ZshMissing[0] -ne $helper) {
        throw 'Expected a missing console helper to disable the Zsh bridge'
    }
    [IO.File]::WriteAllText((Join-Path $zshDir $helper), '')
    if (!(Test-TrialZshRuntime)) { throw 'Expected the complete runtime to pass validation' }
} finally { $fixture.Delete($true) }
