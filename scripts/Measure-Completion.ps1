#requires -Version 7.6
param(
    [Parameter(Mandatory)][string]$Kit,
    [Parameter(Mandatory)][ValidateSet('Direct','Mcp','Shared')][string]$Mode,
    [string]$Csv
)
$ErrorActionPreference = 'Stop'
$startup = [Diagnostics.Stopwatch]::StartNew()
& $Kit -CarapaceMode $Mode -LiveCompletion -NoPrompt -NoPredictor -NoFzf -CompletionTimeoutMs 5000
try {
    if ($Mode -eq 'Shared') { Start-CompletionKit -Wait }
    $startup.Stop()
    $cases = [ordered]@{
        'base64 --de'='--decode'
        'base64 --he'='--help'
        'base64 --wr'='--wrap'
        'base64 --ig'='--ignore-garbage'
        'clang --ver'='--version'
        'clang --he'='--help'
        'base64 --dec'='--decode'
        'clang --vers'='--version'
    }
    $rows = foreach ($line in $cases.Keys) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $matchesForLine = (TabExpansion2 $line $line.Length).CompletionMatches
        $watch.Stop()
        $status = Get-CompletionKitStatus
        $source = Get-CliCompletionSource $line.Split(' ')[0]
        if ($source.Bridge -ne 'zsh' -or $matchesForLine.CompletionText -notcontains $cases[$line]) {throw "Failed $line"}
        [pscustomobject]@{
            Mode = $Mode
            Line = $line
            Milliseconds = [Math]::Round($watch.Elapsed.TotalMilliseconds,1)
            StartupMs = [Math]::Round($startup.Elapsed.TotalMilliseconds,1)
            HostUs = $status.LastHostUs
            ZleUs = $status.LastZleUs
            Expected = $cases[$line]
            Results = ($matchesForLine.CompletionText -join ' ')
            Starts = $status.ZshStarts
            HostRequests = $status.ZshRequests
            Hits = $status.CacheHits
            Failures = $status.Failures
            Fallbacks = $status.ZshFallbacks
        }
    }
    if ($status.CacheHits -or $status.Failures -or $status.ZshFallbacks) {throw 'Unexpected cache hit or error'}
    if ($Mode -ne 'Direct' -and ($status.ZshStarts -ne 1 -or $status.ZshRequests -ne $cases.Count)) {throw 'Expected one Zsh host'}
    if ($Csv) { $rows | Export-Csv -LiteralPath $Csv -NoTypeInformation }
    $rows | Format-Table Line,Milliseconds,Starts,HostRequests,Hits,Failures,Fallbacks
} finally { Reset-CompletionKit }
