#requires -Version 7.6
# Run only in a fresh disposable shell.
param([switch]$Predict,[switch]$Fuzzy)
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference='Stop'
$root="$PSScriptRoot\..\scratch\test-$PID-$([guid]::NewGuid().ToString('N'))"
$moduleRoot="$root\Modules"
$runner="$PSScriptRoot\..\Try-Shared.ps1"
$settings=@{CacheDir="$root\cache";Predict=$Predict;Fuzzy=$Fuzzy}
$api=$ExecutionContext.InvokeCommand
$old=$env:PSModulePath
$oldPath=$env:PATH
$oldPref=$PSModuleAutoLoadingPreference
function Assert-Check([bool]$ok,[string]$title){if(!$ok){throw "Failed $title"};"OK $title"}
function Assert-Missing($name){
    try {& $name;throw 'Unexpected success'}catch [Management.Automation.CommandNotFoundException]{
        if($_.FullyQualifiedErrorId -ne 'CommandNotFoundException'){throw}
    }
}
function New-TestModule($name,$command,$msg){
    $null=[IO.Directory]::CreateDirectory("$moduleRoot\$name")
    [IO.File]::WriteAllText("$moduleRoot\$name\$name.psm1","function $command { '$msg' }`nExport-ModuleMember -Function '$command'`n")
}
$null=[IO.Directory]::CreateDirectory("$root\bin")
New-TestModule TestFxA Read-DiscoveryFx one
New-TestModule TestFxB Get-DiscoveryFxVerb implicit
New-TestModule TestFxC zqfxmodule bare
New-TestModule TestFxD Test-DiscoveryFxD qualified
$env:PSModulePath="$moduleRoot;$old"
Start-Sleep -Milliseconds 500
try{
    $s=& $runner @settings
    Assert-Check (!$s.Stale -and !$s.Reused -and $s.NameCount -gt 0) 'built index'
    Assert-Check ((& $runner @settings) -eq $s) 'idempotent'
    if ($Fuzzy -and $Predict) {
        Assert-Check ($s.FuzzyStatus -eq 'Ready') 'ordered index available'
        $p=$s.Predictions
        Assert-Missing Read-DisoveryFx
        Assert-Missing Red-DiscoveryFx
        Assert-Check ($s.Predictions -eq $p+2) 'verb or noun single edit only'
        Assert-Missing Read-zqxzzzz123
        Assert-Check ($s.Predictions -eq $p+2) 'no similar export stays on native path'
        & { function Read-DisoveryFx { 'shadow' }; Assert-Check ((Read-DisoveryFx) -eq 'shadow') 'session function wins despite similar export' }
    }
    Assert-Check ((Read-DiscoveryFx) -ceq 'one') 'cmdlet style module autoload'
    Assert-Check ((DiscoveryFxVerb) -ceq 'implicit') 'implicit Get- module autoload'
    Assert-Check ((zqfxmodule) -ceq 'bare') 'bare export'
    Assert-Check ((TestFxD\Test-DiscoveryFxD) -ceq 'qualified') 'qualified autoload'
    Assert-Check ((Get-PSSubsystem -Kind FeedbackProvider).Implementations.Name -contains 'General Feedback') 'General Feedback present'
    $h=$s.Hits;$p=$s.Predictions
    Assert-Missing zqfxabsent
    Assert-Missing ZQFXABSENT
    Assert-Check ($(if($Predict){$s.Predictions -ge $p+2}else{$s.Hits -gt $h})) 'miss and case handling'
    # A scope-local function and alias must win immediately.
    & {function zqfxabsent {'local'}; Assert-Check ((zqfxabsent) -ceq 'local') 'new scope-local function'}
    Assert-Missing zqfxabsent
    Assert-Missing zqfxabsent
    & {Set-Alias -Name zqfxabsent -Value Get-Date; Assert-Check ((zqfxabsent) -is [datetime]) 'new scope-local alias'}
    Assert-Missing zqfxnoun
    & {function Get-zqfxnoun {'noun'}; Assert-Check ((zqfxnoun) -ceq 'noun') 'new implicit Get- function'}
    Assert-Missing zqfxprobe
    $env:PATH="$root\bin;$oldPath"
    Assert-Missing zqfxprobe
    [IO.File]::WriteAllText("$root\bin\zqfxprobe.cmd","@echo added`r`n")
    Assert-Check ((zqfxprobe) -ceq 'added') 'new executable in existing PATH'
    $env:PATH=$oldPath
    Assert-Missing zqfxprobe
    $env:PATH="$root\bin;$oldPath"
    Assert-Check ((zqfxprobe) -ceq 'added') 'PATH reorder'
    $env:PATH=$oldPath
    Assert-Missing zqfxnew
    New-TestModule TestFxNew zqfxnew new
    Assert-Check ($s.Stale -and (zqfxnew) -ceq 'new') 'new module, native fallback'
    & $runner -Undo
    $s=& $runner @settings
    Assert-Check (!$s.Reused) 'changed module tree rebuild'
    Assert-Missing zqfxedited
    New-TestModule TestFxNew zqfxedited edit
    for($i=0;$i -lt 30 -and !$s.Stale;$i++){Start-Sleep -Milliseconds 20}
    Assert-Check ($s.Stale) 'nested file change invalidates index'
    & $runner -Undo
    $s=& $runner @settings
    $env:PSModulePath=$old
    Assert-Check ($s.Stale) 'module path changes bypass'
    $env:PSModulePath="$moduleRoot;$old"
    Assert-Check ($s.Errors -eq 0) 'no internal errors'
    & $runner -Undo
    & $runner -Undo
    Assert-Check (!$api.CommandNotFoundAction -and !$api.PreCommandLookupAction -and $null -eq $global:LocalDiscoveryTrialV1) 'undo twice'
    $api.CommandNotFoundAction={param($name,$event)}
    $blocked=$false
    try{& $runner @settings}catch{$blocked=$_.Exception.Message -match 'Existing lookup hook'}
    Assert-Check ($blocked -and $null -ne $api.CommandNotFoundAction) 'existing hooks untouched'
    $api.CommandNotFoundAction=$null
    Assert-Check ($oldPref -eq $PSModuleAutoLoadingPreference -and $oldPath -ceq $env:PATH -and $env:PSModulePath -ceq "$moduleRoot;$old") 'native settings unchanged'
}finally{
    & $runner -Undo
    $env:PATH=$oldPath
    $env:PSModulePath=$old
}
