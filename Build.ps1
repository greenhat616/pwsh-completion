#requires -Version 7.2
# Compatibility entry point. All build and verification commands live in justfile.
[CmdletBinding()]
param(
    [ValidateSet('All','Format','Check','Test','Vet','Build','Install')]
    [string]$Task = 'All',
    [string]$DeployToKit = $env:COMPLETION_KIT
)
$ErrorActionPreference = 'Stop'
$recipe = $Task.ToLowerInvariant()
if ($recipe -eq 'format') { $recipe = 'fmt' }
if ($Task -eq 'All' -and $PSBoundParameters.ContainsKey('DeployToKit')) { $recipe = 'install' }
$previousKit = $env:COMPLETION_KIT
if ($recipe -eq 'install') {
    if (!$DeployToKit) { throw 'Supply -DeployToKit or set COMPLETION_KIT.' }
    $env:COMPLETION_KIT = (Resolve-Path -LiteralPath $DeployToKit).Path
}
try {
    Push-Location -LiteralPath $PSScriptRoot
    try {
        & mise.exe exec -- just $recipe
        if ($LASTEXITCODE) { throw "just $recipe failed (exit $LASTEXITCODE)" }
    } finally { Pop-Location }
} finally { $env:COMPLETION_KIT = $previousKit }
