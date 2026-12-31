#requires -Version 7.6
[CmdletBinding(DefaultParameterSetName='Enable')]
param(
    [Parameter(ParameterSetName='Enable')][switch]$Predict,
    [Parameter(ParameterSetName='Enable')][switch]$Feedback,
    [Parameter(ParameterSetName='Enable')][switch]$Fuzzy,
    [Parameter(ParameterSetName='Enable')][switch]$Refresh,
    [Parameter(ParameterSetName='Enable')][string]$CacheDir="$PSScriptRoot\cache",
    [Parameter(Mandatory,ParameterSetName='Undo')][switch]$Undo,
    [Parameter(Mandatory,ParameterSetName='Status')][switch]$Status
)
$ErrorActionPreference='Stop'
if($Fuzzy){$Feedback=$true}
$state=$ExecutionContext.SessionState.PSVariable.GetValue('global:LocalDiscoveryTrialV1')
if ($Status){if($state){$state}else{'Inactive'};return}
if ($state){
    if($state.GetType().FullName -ne 'LocalDiscovery.Trial'){throw 'State variable in use'}
    if(!$Refresh -and !$Undo){
        if ($state.Predict -ne [bool]$Predict -or $state.FeedbackEnabled -ne [bool]$Feedback -or $state.FuzzyEnabled -ne [bool]$Fuzzy -or $state.Stale){throw 'Use -Undo before changing modes or reopening a stale index.'}
        $state;return
    }
    $state.Dispose()
    $ExecutionContext.SessionState.PSVariable.Remove('global:LocalDiscoveryTrialV1')
}
if($Undo){return}
if(!$IsWindows -or $ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage'){throw 'Requires Windows PowerShell Core in FullLanguage mode.'}
if($ExecutionContext.InvokeCommand.PreCommandLookupAction -or $ExecutionContext.InvokeCommand.PostCommandLookupAction -or $ExecutionContext.InvokeCommand.CommandNotFoundAction){throw 'Existing lookup hook. No changes made.'}
$null=[Reflection.Assembly]::LoadFrom("$PSScriptRoot\LocalDiscovery.dll")
$user=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$key="$user|$PSHome|$($PSVersionTable.PSVersion)|$([Environment]::Is64BitProcess)|$PSCulture"
$trial=[LocalDiscovery.Trial]::new($ExecutionContext.InvokeCommand,[IO.Path]::GetFullPath($CacheDir,$PWD.ProviderPath),$key)
$mutex=[Threading.Mutex]::new($false,"Local\PwshLookup-$($trial.Key)")
$held=$false
try{
    try {$held=$mutex.WaitOne(30000)}catch [Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw 'Index build busy. Retry later.'}
    $trial.Inspect()
    if($Refresh -or !$trial.ReadIndex()){
        $inventory=@(Get-Module -ListAvailable -SkipEditionCheck -ErrorAction Stop)
        $exports=foreach($m in $inventory){$m.ExportedCommands.Keys}
        $trial.Build([string[]]$exports,$inventory.Length)
    }
    $trial.Enable([bool]$Predict,[bool]$Feedback)
    if($Fuzzy){$trial.PrepareFuzzy($ExecutionContext.SessionState)}
    $global:LocalDiscoveryTrialV1=$trial
    $trial
}catch{
    $trial.Dispose()
    throw
}finally{
    if($held){$mutex.ReleaseMutex()}
    $mutex.Dispose()
}
