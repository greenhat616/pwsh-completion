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
    $fake={
        param([switch]$Lazy,$CarapaceMode,$CompletionTimeoutMs,$NoPrompt,$NoFzf,$NoPredictor)
        $global:loads++
        Register-ArgumentCompleter -NativeFallback -ScriptBlock { 'expanded' }
        function global:Start-CompletionKit { param([switch]$Wait,$Warmup) }
    }
    [IO.File]::WriteAllText("$dir\Try-PowerShell.ps1",$fake.ToString())
    function Assert-Match([string]$line,[string]$value) {
        $actual=(TabExpansion2 $line $line.Length).CompletionMatches.CompletionText
        if ($actual -cnotcontains $value) { throw "Unexpected completion for $line ($actual)" }
    }
    $global:loads=0
    Register-ArgumentCompleter -Native -CommandName customfixture -ScriptBlock { 'priority' }
    & "$dir\Start-Quick.ps1" -Selection "$dir\selection.json" -OnReady {$global:callback=$true}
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
    Assert-Match 'testapp unknown' 'expanded'
    if ($global:loads -ne 1 -or !$global:callback) {throw 'Handoff failed'}
    if ($ExecutionContext.Events.Subscribers.SourceIdentifier -contains 'PowerShell.OnIdle') {throw 'Leaked idle subscription'}
    'OK startup completions, priority, edits and one-time handoff'
} finally {
    Pop-Location
    $dir.Delete($true)
}
