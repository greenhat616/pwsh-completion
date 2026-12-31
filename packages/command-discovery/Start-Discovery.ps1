#requires -Version 7.6
# Opt-in background construction. Only the caller can install its own hooks.
[CmdletBinding(DefaultParameterSetName='Start')]
param(
    [Parameter(ParameterSetName='Start')][string]$CacheDir="$PSScriptRoot\cache",
    [Parameter(ParameterSetName='Start')][switch]$Predict,
    [Parameter(Mandatory,ParameterSetName='Wait')][switch]$Wait,
    [Parameter(Mandatory,ParameterSetName='Cancel')][switch]$Cancel
)
$ErrorActionPreference='Stop'
$runner="$PSScriptRoot\Try-Shared.ps1"
$pending=$ExecutionContext.SessionState.PSVariable.GetValue('global:LocalDiscoveryWarmupV1')
if ($pending) {
    if ($pending.Entry -ne $PSCommandPath) { throw 'A different discovery warmup is active.' }
    if (!$Wait -and !$Cancel) { throw 'Discovery is already starting. Use -Wait or -Cancel.' }
    $ExecutionContext.SessionState.PSVariable.Remove('global:LocalDiscoveryWarmupV1')
    Unregister-Event -SourceIdentifier $pending.Id -Force -ErrorAction Ignore
    try {
        if ($Cancel) { $pending.Worker.Stop(); return }
        $null=$pending.Worker.EndInvoke($pending.Handle)
        if ($pending.Worker.HadErrors) { throw $pending.Worker.Streams.Error[0] }
    } finally { $pending.Worker.Dispose() }

    # PATH, modules or command lookup handlers may have changed while building.
    # Revalidate under the same mutex. Never rescan synchronously from an event.
    $options=$pending.Options
    $state=& $runner @options -CachedOnly
    if (!$state) { Write-Warning 'Discovery cache changed during warmup. Native lookup remains active.' }
    return $state
}
if ($Cancel) { return }
if ($Wait) { return $ExecutionContext.SessionState.PSVariable.GetValue('global:LocalDiscoveryTrialV1') }

$options=@{ CacheDir=[IO.Path]::GetFullPath($CacheDir,$PWD.ProviderPath); Predict=[bool]$Predict; Fuzzy=$true }
$state=& $runner @options -CachedOnly
if ($state) { return $state }

$worker=[powershell]::Create()
$id="LocalDiscovery.$([guid]::NewGuid().ToString('N'))"
try {
    # The worker has a separate session and always disposes its file watchers.
    $null=$worker.AddScript({
        param($path,$settings,$autoload)
        $ErrorActionPreference='Stop'
        # The preference participates in the shared fuzzy inventory signature.
        if ($null -ne $autoload) { $global:PSModuleAutoLoadingPreference=$autoload }
        try { $null=& $path @settings }
        finally { & $path -Undo }
    }).AddArgument($runner).AddArgument($options).AddArgument(
        $ExecutionContext.SessionState.PSVariable.GetValue('PSModuleAutoLoadingPreference'))
    $pending=@{ Entry=$PSCommandPath; Worker=$worker; Options=$options; Id=$id }
    $global:LocalDiscoveryWarmupV1=$pending
    $null=Register-ObjectEvent -InputObject $worker -EventName InvocationStateChanged -SourceIdentifier $id -SupportEvent -MessageData $pending -Action {
        if ($EventArgs.InvocationStateInfo.State -in 'Completed','Failed','Stopped' -and
            $global:LocalDiscoveryWarmupV1.Id -eq $Event.MessageData.Id) {
            try { $null=& $Event.MessageData.Entry -Wait }
            catch { Write-Warning "Discovery warmup failed. $($_.Exception.Message)" }
        }
    }
    $pending.Handle=$worker.BeginInvoke()
} catch {
    Unregister-Event -SourceIdentifier $id -Force -ErrorAction Ignore
    $worker.Dispose()
    $ExecutionContext.SessionState.PSVariable.Remove('global:LocalDiscoveryWarmupV1')
    throw
}
