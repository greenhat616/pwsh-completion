#requires -Version 7.6
param(
    [string]$Kit=$env:COMPLETION_KIT,
    [ValidateSet('Live','Indexed','Alias','Compare')][string]$Mode='Compare',
    [ValidateRange(1,100)][int]$Rounds=10
)
$ErrorActionPreference='Stop'
$bin=(Resolve-Path "$PSScriptRoot\..\bin").Path
if ($Mode -eq 'Compare') {
    & "$PSHOME\pwsh.exe" -NoProfile -File "$PSScriptRoot\Measure-Native.ps1" -Kit $Kit -Rounds $Rounds
    if ($LASTEXITCODE) {throw 'Native comparison failed'}
    foreach ($variant in 'Live','Indexed','Alias') {
        & "$PSHOME\pwsh.exe" -NoProfile -File $PSCommandPath -Kit $Kit -Mode $variant -Rounds $Rounds
        if ($LASTEXITCODE) {throw "Comparison failed for $variant"}
    }
    foreach ($variant in 'Native','Live','Indexed','Alias') {
        $all=Import-Csv "$bin\$variant.csv"
        $rows=@($all | Where-Object Round -ne 0)
        $ordered=@($rows.Ms | ForEach-Object {[double]$_} | Sort-Object)
        $n=$ordered.Count
        [pscustomobject]@{Mode=$variant;N=$n;StartupMs=$all[0].StartupMs;FirstMs=$all[0].Ms
            Median=($ordered[$n/2-1]+$ordered[$n/2])/2;P95=$ordered[[math]::Ceiling($n*0.95)-1];Max=$ordered[-1]}
    }
    return
}
$cases= & "$PSScriptRoot\ComparisonCases.ps1"
$timer=[Diagnostics.Stopwatch]::StartNew()
& $Kit -CarapaceMode Shared -LiveCompletion:($Mode -eq 'Live') -NoPrompt -NoFzf -NoPredictor -CompletionTimeoutMs 5000
try {
    if ($Mode -eq 'Alias') {
        $pinned=@(& (Join-Path (Split-Path $Kit) 'Try-FastLookup.ps1') -Name base64,clang)
        if ($pinned.Count -ne 2) {throw 'Alias experiment requires two available command names'}
    }
    Start-CompletionKit -Wait
    $startup=$timer.ElapsedMilliseconds
    $prev=Get-CompletionKitStatus
    $rows=foreach ($round in 0..$Rounds) {
        foreach ($line in $cases.Keys) {
            $timer.Restart()
            $choices=(TabExpansion2 $line $line.Length).CompletionMatches
            $timer.Stop()
            $status=Get-CompletionKitStatus
            $values=$choices.CompletionText -join ' '
            if ($values -cne ($cases[$line] -join ' ') -or $status.CacheHits -or $status.Failures -or $status.ZshFallbacks) {
                throw "Bad reply for $line -> $values"
            }
            if ($Mode -eq 'Live') {
                if ($status.ZshRequests -ne $prev.ZshRequests+1) {throw 'Expected a live Zsh request'}
            } elseif ($status.LastSource -ne 'zsh-index' -or $status.SharedIndexHits -ne $prev.SharedIndexHits+1) {
                throw 'Expected a Zsh snapshot. Rebuild the base64 and clang indexes first.'
            }
            [pscustomobject]@{Round=$round;Line=$line;Ms=[math]::Round($timer.Elapsed.TotalMilliseconds,3)
                Count=$choices.Count;Results=$values;Source=$status.LastSource;HostUs=$status.LastHostUs
                ZleUs=$status.LastZleUs;CacheHits=$status.CacheHits;StartupMs=$startup;PID=$status.ZshHostPID}
            $prev=$status
        }
    }
    $rows | Export-Csv -LiteralPath "$bin\$Mode.csv" -NoTypeInformation
} finally {Reset-CompletionKit}
