#requires -Version 7.6
# Two pwsh processes join one index. The live reader starts before the writer records a miss.
param([string]$Result,[switch]$Reader,[string]$Exchange)
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference='Stop'
if(!$Reader){
    $Exchange="$PSScriptRoot\..\scratch\exchange-$PID-$([guid]::NewGuid().ToString('N'))"
    $null=[IO.Directory]::CreateDirectory($Exchange)
}
function Wait-ForSignal([string]$signal){
    $timeout=[Diagnostics.Stopwatch]::StartNew()
    while(![IO.File]::Exists("$Exchange\$signal")){
        if($timeout.Elapsed.TotalSeconds -gt 30){throw "Timeout waiting for $signal"}
        [Threading.Thread]::Sleep(30)
    }
}
function Write-Signal([string]$signal){[IO.File]::WriteAllText("$Exchange\$signal",'1')}
if(!$Reader){
    $child=Start-Process -FilePath "$PSHOME\pwsh.exe" -ArgumentList @('-NoLogo','-NoProfile','-File',('"'+$PSCommandPath+'"'),'-Reader','-Exchange',('"'+$Exchange+'"')) -WindowStyle Hidden -PassThru -RedirectStandardError "$Exchange\child.err"
}
try{
    $s=& "$PSScriptRoot\..\Try-Shared.ps1" -CacheDir "$Exchange\cache"
    if($Reader){ Write-Signal Ready; Wait-ForSignal Recorded }
    else{Wait-ForSignal Ready}
    $clock=[Diagnostics.Stopwatch]::StartNew()
    try {zxqsharedmissing674912;throw 'Unexpected result'}catch [Management.Automation.CommandNotFoundException]{}
    $clock.Stop()
    $row=[pscustomobject]@{Role=if($Reader){'Reader'}else{'Writer'};Process=$PID;Generation=$s.Generation;Reused=$s.Reused;Hits=$s.Hits;Writes=$s.Writes;Errors=$s.Errors;Ms=[math]::Round($clock.Elapsed.TotalMilliseconds,3)}
    if($Reader){
        if($s.Hits -ne 1 -or $s.Writes -ne 0){throw 'Miss not shared'}
        $row|Export-Csv "$Exchange\read.csv" -NoTypeInformation
        return
    }
    Write-Signal Recorded
    if(!$child.WaitForExit(30000) -or $child.ExitCode){throw (Get-Content "$Exchange\child.err" -Raw)}
    $other=Import-Csv "$Exchange\read.csv"
    if($other.Generation -ne $row.Generation -or $s.Writes -lt 1 -or $other.Reused -eq [string]$s.Reused){throw 'Expected a single index build and shared miss'}
    if ($Result) { @($row,$other) | Export-Csv -LiteralPath $Result -NoTypeInformation }
    @($row,$other)|Format-Table
}finally{
    & "$PSScriptRoot\..\Try-Shared.ps1" -Undo
    if($child){$child.Dispose()}
}
