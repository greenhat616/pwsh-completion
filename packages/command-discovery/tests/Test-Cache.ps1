#requires -Version 7.6
# Corrupt only disposable trial data and check fallback.
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference='Stop'
$cache="$PSScriptRoot\..\scratch\guard-$PID-$([guid]::NewGuid().ToString('N'))"
$runner="$PSScriptRoot\..\Try-Shared.ps1"
function Invoke-Missing {
    try {zxq-cachecheck;throw 'expected failure'}catch [Management.Automation.CommandNotFoundException]{}
}
function Test-Condition($ok,$label){
    if(!$ok){throw $label}
    "OK $label"
}
try{
    $s=& $runner -CacheDir $cache
    $tag = [LocalDiscovery.Trial].GetMethod('CloudTag', [Reflection.BindingFlags]'NonPublic, Static')
    foreach ($variant in 0..15) {
        $value = 0x9000001au -bor ($variant -shl 12)
        if (!$tag.Invoke($null, @([uint32]$value))) { throw "Unexpected Cloud Files tag rejection $variant" }
    }
    foreach ($value in 0xa000000cu, 0xa0000003u, 0x9000001cu, 0x9001001au, 0u) {
        if ($tag.Invoke($null, @([uint32]$value))) { throw "Unexpected tag accepted $value" }
    }
    'OK Cloud Files tag range excludes links and unknown tags'
    Invoke-Missing
    $index=$s.IndexFile
    $files=@(Get-ChildItem -LiteralPath (Split-Path $index) -Filter '*.miss')
    Test-Condition ($files.Length -eq 1) 'one slot for hyphenated name'
    $slot=$files[0].FullName
    $key=[IO.File]::ReadAllText($slot).Split('|')[0]
    Test-Condition ($key -match '^[0-9A-F]{64}$') 'no literal miss name'
    Invoke-Missing
    Test-Condition ($s.Hits -eq 1) 'confirmed hit'
    [IO.File]::WriteAllText($slot, "$key|$([DateTime]::UtcNow.AddMinutes(-11).Ticks)")
    Invoke-Missing
    Test-Condition ($s.Hits -eq 1 -and $s.Writes -eq 2) 'expired entry ignored and replaced'
    [IO.File]::WriteAllText($slot, ('0'*64)+'|'+[DateTime]::UtcNow.Ticks)
    Invoke-Missing
    Test-Condition ($s.Hits -eq 1 -and $s.Writes -eq 3) 'slot collision ignored'
    [IO.File]::WriteAllText($slot,'broken')
    Invoke-Missing
    Test-Condition ($s.Hits -eq 1 -and $s.Writes -eq 4) 'corrupt miss ignored'
    $api=$ExecutionContext.InvokeCommand
    $saved=$api.CommandNotFoundAction
    $custom=[EventHandler[System.Management.Automation.CommandLookupEventArgs]]{param($sender,$args2) if($sender -eq 'zxq-cachecheck'){$args2.CommandScriptBlock={'custom'}}}
    $api.CommandNotFoundAction=$custom
    Test-Condition ((zxq-cachecheck) -ceq 'custom') 'later lookup handler wins'
    & $runner -Undo
    Test-Condition ($api.CommandNotFoundAction -eq $custom) 'undo keeps later handler'
    $api.CommandNotFoundAction=$null
    [IO.File]::WriteAllText($index,'{')
    $other=& $runner -CacheDir $cache
    Test-Condition (!$other.Reused -and $other.Generation -ne $s.Generation) 'broken index rebuilt'
    Invoke-Missing
    Test-Condition ($other.Hits -eq 0 -and $other.Writes -eq 1) 'old generation rejected'
}finally{
    & $runner -Undo
}
