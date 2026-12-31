#requires -Version 7.6
# Disposable test process. The targets below are data passed to General Feedback.
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference='Stop'
$dir="$PSScriptRoot\..\scratch\feedback-$PID-$([guid]::NewGuid().ToString('N'))"
$runner="$PSScriptRoot\..\Try-Shared.ps1"
$opts=@{Feedback=$true;CacheDir="$dir\cache"}
$null=[IO.Directory]::CreateDirectory("$dir\bin")
$oldPath=$env:PATH
$oldMp=$env:PSModulePath
$original=(Get-PSSubsystem -Kind FeedbackProvider).Implementations
$native=[Activator]::CreateInstance(($original|Where-Object Name -eq 'General Feedback').ImplementationType,$true)
$api=$ExecutionContext.InvokeCommand
function Test-FB([bool]$ok,$title){if(!$ok){throw "Failed $title"};"OK $title"}
function Read-FB($n){
    $record=[Management.Automation.ErrorRecord]::new([Management.Automation.CommandNotFoundException]::new(),'CommandNotFoundException','ObjectNotFound',$n)
    $ctx=[Management.Automation.Subsystem.Feedback.FeedbackContext]::new('CommandNotFound',$n,$pwd,$record)
    ConvertTo-Json -InputObject ($native.GetFeedback($ctx,[Threading.CancellationToken]::None)) -Depth 10 -Compress
}
Push-Location -LiteralPath $dir
try {
    $set='Get-ChilItem','Get-Proces','gt','zzqnaaaa','Get-CildItem','Get-Dte','Get-ChidlItem','gEt-ChIlItEm','Get-Dat','ipconfi','wher','Get-It','Get-Comman','Get-Cultre','Get-Servic','cdz','llx','Get-PSDriv','Get-Hlep','Get-Verbz','xyz:a','中文测试','dir\zzz','Get_ChilItem'
    $expected=@{}
    foreach($word in $set){$expected[$word]=Read-FB $word}
    $s=& $runner @opts
    $tested=0
    foreach($word in $set){
        foreach($r in 1,2){
            $current=Read-FB $word
            if($current -cne $expected[$word]){throw "Different output $word $r $current vs $($expected[$word])"}
            $tested++
        }
    }
    Test-FB ($s.FeedbackHits -gt 0) "full response including ordering/layout and null results ($tested comparisons)"
    $prior=$s.FeedbackHits
    $direct=@(Get-Command -UseFuzzyMatching -FuzzyMinimumDistance 1 -Name Get-Proces)
    Test-FB ($direct[0] -is [Management.Automation.CommandInfo] -and $s.FeedbackHits -eq $prior) 'normal Get-Command stays native'
    $null=Read-FB 'Get-ChilItem'
    $h=$s.FeedbackHits
    $q=$s.FeedbackQueries
    [IO.File]::WriteAllText("$dir\Get-ChilItem.cmd","@echo test")
    $local=Read-FB 'Get-ChilItem'
    Test-FB ($local.Contains('.\\Get-ChilItem') -and $s.FeedbackHits -eq $h -and $s.FeedbackQueries -eq $q) 'current directory takes priority'
    & $runner -Undo
    Test-FB ((Read-FB 'Get-ChilItem') -ceq $local) 'local file output matches native'
    [IO.File]::Move("$dir\Get-ChilItem.cmd","$dir\renamed.cmd")
    $s=& $runner @opts
    Test-FB ((Read-FB 'Get-ChilItem') -ceq $expected['Get-ChilItem']) 'renamed local file stops taking priority'
    $n='zzqnaaaa'
    Test-FB ((Read-FB $n) -eq 'null') 'empty candidate list'
    Set-Alias -Name zzqnaaa -Value Get-Date
    $alias=Read-FB $n
    Test-FB ($alias.Contains('zzqnaaa')) 'new similar alias'
    Remove-Alias zzqnaaa
    Test-FB ((Read-FB $n) -eq 'null') 'removed alias'
    function zzqnaaa { 'example' }
    Test-FB ((Read-FB $n).Contains('zzqnaaa')) 'new similar function'
    Remove-Item Function:\zzqnaaa
    $env:PATH="$dir\bin;$oldPath"
    $target='zzqtest.exe'
    Test-FB ((Read-FB $target) -eq 'null') 'empty PATH directory'
    [IO.File]::WriteAllText("$dir\bin\zzqtesta.exe","test data only")
    $new=Read-FB $target
    & $runner -Undo
    $reference=Read-FB $target
    Test-FB ($new -ceq $reference -and $new.Contains('zzqtesta.exe')) 'new PATH executable refreshes native list'
    $s=& $runner @opts
    $env:PATH=$oldPath
    Test-FB ((Read-FB $target) -eq 'null') 'removed PATH entry'
    $env:PSModulePath="$oldMp;$dir\bin"
    $h=$s.FeedbackHits
    Test-FB ((Read-FB 'Get-ChilItem') -ceq $expected['Get-ChilItem'] -and $s.FeedbackHits -eq $h) 'changed module environment bypass'
    $env:PSModulePath=$oldMp
    $probe='zzqfbguard'
    $null=Read-FB $probe
    $slot=Get-ChildItem -Path (Split-Path $s.IndexFile) -Filter '*.feedback'|Sort-Object LastWriteTimeUtc -Descending|Select-Object -First 1
    $q=$s.FeedbackQueries
    [IO.File]::WriteAllText($slot.FullName,'{')
    Test-FB ((Read-FB $probe) -eq 'null' -and $s.FeedbackQueries -eq $q+1) 'damaged cache recomputed'
    $r=[IO.File]::ReadAllText($slot.FullName)|ConvertFrom-Json
    $r.Created=0
    [IO.File]::WriteAllText($slot.FullName,($r|ConvertTo-Json -Compress))
    Test-FB ((Read-FB $probe) -eq 'null' -and $s.FeedbackQueries -eq $q+2) 'expired record recomputed'
    Test-FB ($s.FeedbackErrors -eq 0) 'no internal failures'
    & $runner -Undo
    Test-FB (!$api.PostCommandLookupAction -and !$api.PreCommandLookupAction -and !$api.CommandNotFoundAction) 'all trial hooks removed'
    Test-FB (($original.Id -join ',') -ceq ((Get-PSSubsystem -Kind FeedbackProvider).Implementations.Id -join ',')) 'provider list intact'
}finally{
    $env:PATH=$oldPath
    $env:PSModulePath=$oldMp
    & $runner -Undo
    Pop-Location
}
