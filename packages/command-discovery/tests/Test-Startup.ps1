#requires -Version 7.6
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference='Stop'
$runner="$PSScriptRoot\..\Try-Shared.ps1"
$starter="$PSScriptRoot\..\Start-Discovery.ps1"
$cache="$PSScriptRoot\..\scratch\startup-$PID-$([guid]::NewGuid().ToString('N'))"
$api=$ExecutionContext.InvokeCommand
function Assert-Native {
    if ($api.PreCommandLookupAction -or $api.PostCommandLookupAction -or $api.CommandNotFoundAction) {
        throw 'A partial startup left a command hook installed'
    }
}
try {
    if (& $runner -CacheDir $cache -CachedOnly -Fuzzy) {throw 'Expected a cache miss'}
    Assert-Native
    $null=& $starter -CacheDir $cache
    $state=& $starter -Wait
    if (!$state.Reused -or !$state.FuzzyReused -or $state.FuzzyStatus -ne 'Ready') {
        throw 'Cache was not built in the worker'
    }
    & $runner -Undo
    $state=& $starter -CacheDir $cache
    if (!$state.Reused -or !$state.FuzzyReused -or $global:LocalDiscoveryWarmupV1) {throw 'Unexpected worker on a cache hit'}
    & $runner -Undo
    $null=& $starter -CacheDir "$cache\cancel"
    & $starter -Cancel
    Assert-Native
    # Explicit All and the implicit default use different inventory signatures.
    $global:PSModuleAutoLoadingPreference='All'
    $null=& $starter -CacheDir "$cache\auto"
    $timer=[Diagnostics.Stopwatch]::StartNew()
    while ($global:LocalDiscoveryWarmupV1 -and $timer.Elapsed.TotalSeconds -lt 30) {
        Start-Sleep -Milliseconds 50
    }
    if (!$global:LocalDiscoveryTrialV1.FuzzyReused) {throw 'Automatic activation failed'}
    & $runner -Undo
    Assert-Native
    if (Get-EventSubscriber -Force | Where-Object SourceIdentifier -like 'LocalDiscovery.*') {throw 'Leaked event subscription'}
    'OK cache miss, wait, reuse, cancel and automatic activation'
} finally {
    & $starter -Cancel
    & $runner -Undo
}
