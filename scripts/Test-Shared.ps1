#requires -Version 7.6
[CmdletBinding()]
param(
    [string]$Kit = $env:COMPLETION_KIT,
    [switch]$Client
)
$ErrorActionPreference = 'Stop'
if (!$Kit) { throw 'Set COMPLETION_KIT to Try-PowerShell.ps1.' }

if ($Client) {
    & $Kit -NoPrompt -NoPredictor -NoFzf -CompletionTimeoutMs 5000 -CarapaceMode Shared
    try {
        Start-CompletionKit -Wait
        while ($null -ne ($line = [Console]::ReadLine())) {
            $matchesForLine = @()
            $clock = [Diagnostics.Stopwatch]::StartNew()
            if ($line) { $matchesForLine = (TabExpansion2 $line $line.Length).CompletionMatches }
            $ms = [Math]::Round($clock.Elapsed.TotalMilliseconds,1)
            $state = Get-CompletionKitStatus
            $row = [ordered]@{
                Shell=$PID; Server=$state.ZshHostPID; Joined=$state.SharedJoins
                Worker=$state.WorkerPID; Mcp=$state.SharedMcpRequests; Line=$line; Ms=$ms; HostUs=$state.LastHostUs; ZleUs=$state.LastZleUs
                Values=($matchesForLine.CompletionText -join ','); Errors=($state.Failures+$state.ZshFallbacks)
            }
            [Console]::WriteLine('result:' + ($row | ConvertTo-Json -Compress))
        }
    } finally { Reset-CompletionKit }
    exit
}

function New-TestClient {
    $info = [Diagnostics.ProcessStartInfo]::new("$PSHOME\pwsh.exe")
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WorkingDirectory = $PWD.ProviderPath
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $true
    foreach ($arg in '-NoLogo','-NoProfile','-NonInteractive','-File',$PSCommandPath,'-Kit',$Kit,'-Client') {
        $info.ArgumentList.Add($arg)
    }
    $info.Environment['PWSH_COMPLETION_TEST'] = $testKey
    $info.Environment['WT_SESSION'] = [guid]::NewGuid().ToString()
    [Diagnostics.Process]::Start($info)
}
function Read-TestReply($Process) {
    while ($true) {
        $t = $Process.StandardOutput.ReadLineAsync()
        if (!$t.Wait(30000) -or $null -eq $t.Result) { throw 'Child timed out or exited' }
        if ($t.Result.StartsWith('result:')) { return $t.Result.Substring(7) | ConvertFrom-Json }
    }
}
function Close-TestClient($Process) {
    if (!$Process) { return }
    $Process.StandardInput.Close()
    if (!$Process.WaitForExit(3000)) { $Process.Kill($true) }
    $Process.Dispose()
}
$testKey = [guid]::NewGuid().ToString()
$first = $second = $null
try {
    $first=New-TestClient
    $first.StandardInput.WriteLine('base64 --de')
    $one=Read-TestReply $first
    $one
    $second=New-TestClient
    $second.StandardInput.WriteLine('base64 --he')
    $two=Read-TestReply $second
    $two
    if (!$one.Server -or $one.Server -ne $two.Server -or !$two.Joined -or $one.Shell -eq $two.Shell -or
        $one.Values -ne '--decode' -or $two.Values -ne '--help' -or $one.Errors -or $two.Errors) { throw 'Sharing failed' }
    $first.StandardInput.WriteLine('base64 --ig')
    $second.StandardInput.WriteLine('base64 --wr')
    $a=Read-TestReply $first
    $b=Read-TestReply $second
    $a; $b
    if ($a.Values -ne '--ignore-garbage' -or $b.Values -ne '--wrap' -or $a.Errors -or $b.Errors) {throw 'Crossed replies'}
    $first.StandardInput.WriteLine('go help ver')
    $go1=Read-TestReply $first
    $second.StandardInput.WriteLine('go help bui')
    $go2=Read-TestReply $second
    $go1; $go2
    if (!$go1.Worker -or $go1.Worker -ne $go2.Worker -or $go1.Server -ne $go2.Server -or
        $go1.Values -notmatch 'version' -or $go2.Values -notmatch 'build' -or $go1.Errors -or $go2.Errors) {throw 'MCP sharing failed'}
    Close-TestClient $first
    $first=$null
    $second.StandardInput.WriteLine('base64 --dec')
    $last=Read-TestReply $second
    $last
    if ($last.Server -ne $two.Server -or $last.Values -ne '--decode' -or $last.Errors) { throw 'Shared server died with first client' }
} finally {
    Close-TestClient $first
    Close-TestClient $second
}
if ($one.Server -and !$one.Joined) {
    $server = Get-Process -Id $one.Server -ErrorAction Ignore
    if ($server -and !$server.WaitForExit(5000)) {throw 'Shared host outlived its last client'}
}
