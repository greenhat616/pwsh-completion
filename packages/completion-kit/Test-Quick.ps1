#requires -Version 7.6
param([string]$Root=$PSScriptRoot)
$ErrorActionPreference='Stop'
# Load outside the disposable fixture so the DLL can be deleted on Windows.
$null=[Reflection.Assembly]::LoadFrom("$Root\lib\StartupIndex.dll")
$project="$Root\lib\host\ProjectCompletion.ps1"
if (!(Test-Path $project)) {$project="$PSScriptRoot\..\completion-host\powershell\ProjectCompletion.ps1"}
$dir=[IO.Directory]::CreateTempSubdirectory('startup kit ')
Push-Location -LiteralPath $dir.FullName
try {
    foreach($d in 'lib\carapace','lib\host','Project\Sources') {$null=$dir.CreateSubdirectory($d)}
    Copy-Item "$Root\Start-Quick.ps1" $dir.FullName
    Copy-Item "$Root\lib\StartupIndex.dll" "$dir\lib"
    Copy-Item $project "$dir\lib\host"
    [IO.File]::WriteAllText("$dir\lib\carapace\commands.txt","testapp`n")
    [IO.File]::WriteAllText("$dir\lib\carapace\static.json",'{"testapp ":{"check":"test value","cherry":"other"}}')
    [IO.File]::WriteAllText("$dir\selection.json",'{"hashfixture":{"flags":[{"name":"-a","args":[{"kind":"enum","values":["128","256"]}]}]}}')
    Copy-Item "$Root\lib\PrepareSession.ps1" "$dir\lib"
    $worker={
        param($Prepared,$Options)
        if ($Options.Entered) { $Options.Entered.Set() }
        try {
            if (!$Options.Gate.Wait(12000)) { throw 'Worker gate timed out' }
        } finally { if ($Options.Left) { $Options.Left.Set() } }
        $Prepared.Token=42
    }
    [IO.File]::WriteAllText("$dir\prepare.ps1",$worker.ToString())
    $gate=[Threading.ManualResetEventSlim]::new()
    $fake={
        param([switch]$Lazy,$CarapaceMode,$CompletionTimeoutMs,$NoPrompt,$NoFzf,$NoPredictor,$Stage,$Prepared)
        if ($Stage -eq 'Prepare') {
            function global:Start-CompletionKit { param([switch]$Wait,[switch]$ConnectOnly) }
            return
        }
        if ($Stage -ne 'Activate') {return}
        $global:loads++
        Register-ArgumentCompleter -NativeFallback -ScriptBlock { 'expanded' }
        function global:Start-CompletionKit { param([switch]$Wait,$Warmup) }
    }
    [IO.File]::WriteAllText("$dir\Try-PowerShell.ps1",$fake.ToString())
    function Assert-Match([string]$line,[string]$value) {
        $actual=(TabExpansion2 $line $line.Length).CompletionMatches.CompletionText
        if ($actual -cnotcontains $value) { throw "Unexpected completion for $line ($actual)" }
    }
    # Reset must return while a blocked preparation still owns its runspace.
    $signals=@{
        Gate=[Threading.ManualResetEventSlim]::new()
        Entered=[Threading.ManualResetEventSlim]::new()
        Left=[Threading.ManualResetEventSlim]::new()
    }
    $child=[powershell]::Create()
    try {
        $null=$child.AddScript({
            param($root,$signals)
            $ErrorActionPreference='Stop'
            & "$root\Start-Quick.ps1" -NoPrompt -PrepareScript "$root\prepare.ps1" -PrepareOptions $signals
            if (!$signals.Entered.Wait(10000)) {throw 'Worker did not reach gate'}
            Reset-CompletionKit
            if ($signals.Left.IsSet -or (Get-CompletionKitStatus).StartupPending -or
                $ExecutionContext.Events.Subscribers.SourceIdentifier -contains 'PowerShell.OnIdle') {
                throw 'Reset waited on worker or leaked idle subscription'
            }
        }).AddArgument($dir.FullName).AddArgument($signals).Invoke()
        if ($child.HadErrors) {throw $child.Streams.Error[0]}
    } finally {
        $signals.Gate.Set()
        if ($signals.Entered.IsSet) { $null=$signals.Left.Wait(5000) }
        $child.Dispose()
        foreach ($event in $signals.Values) {$event.Dispose()}
    }
    $global:loads=0
    Register-ArgumentCompleter -Native -CommandName customfixture -ScriptBlock { 'priority' }
    & "$dir\Start-Quick.ps1" -Selection "$dir\selection.json" -OnReady {param($data) $global:callback=$data.Token} -PrepareScript "$dir\prepare.ps1" -PrepareOptions @{Gate=$gate} -NoPrompt
    Assert-Match 'customfixture p' 'priority'
    Assert-Match 'testapp ch' 'check'
    Assert-Match 'hashfixture -a 2' '256'
    Assert-Match 'cd ./Pro/Sou' '.\Project\Sources\'
    foreach ($name in 'app-old','app-new') {
        [IO.File]::WriteAllText("$dir\compose.yaml","services:`n  $($name):`n    image: busybox`n")
        Assert-Match 'docker compose up app-' $name
    }
    foreach ($target in 'build:before','build:after') {
        [IO.File]::WriteAllText("$dir\package.json",(@{scripts=@{$target='echo test'}}|ConvertTo-Json))
        Assert-Match 'npm run bu' $target
    }
    if ($global:loads) {throw 'Eager handoff'}
    Start-CompletionKit
    $null=TabExpansion2 'testapp unknown' 15
    $status=Get-CompletionKitStatus
    if ($global:loads -or !$status.StartupMisses -or $status.StartupStage -ne 'Preparing') {throw 'Worker gate bypassed'}
    $gate.Set()
    Start-CompletionKit -Wait
    Assert-Match 'testapp unknown' 'expanded'
    if ($global:loads -ne 1 -or $global:callback -ne 42) {throw 'Handoff failed'}
    if ($ExecutionContext.Events.Subscribers.SourceIdentifier -contains 'PowerShell.OnIdle') {throw 'Leaked idle subscription'}
    'OK startup completions, priority, edits and one-time handoff'
} finally {
    if ($gate) {$gate.Set(); $gate.Dispose()}
    Pop-Location
    $dir.Delete($true)
}
