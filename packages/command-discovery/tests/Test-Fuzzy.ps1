#requires -Version 7.6
# Run in a disposable Windows pwsh process.
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference='Stop'
$runner=Join-Path $PSScriptRoot '..\Try-Shared.ps1'
$root=Join-Path $PSScriptRoot "..\scratch\fuzzy-$PID-$([guid]::NewGuid().ToString('N'))"
$null=[IO.Directory]::CreateDirectory("$root\bin")
$opts=@{Fuzzy=$true;CacheDir="$root\cache"}
$provider=[Activator]::CreateInstance((Get-PSSubsystem -Kind FeedbackProvider).Implementations.Where({$_.Name -eq 'General Feedback'})[0].ImplementationType,$true)
$api=$ExecutionContext.InvokeCommand
$path0=$env:Path
$modules0=$env:PSModulePath
function Assert-Match($condition,$title){if(!$condition){throw "Failed $title"};"OK $title"}
function Read-Advice([string]$n){
    $e=[Management.Automation.ErrorRecord]::new([Management.Automation.CommandNotFoundException]::new(),'CommandNotFoundException','ObjectNotFound',$n)
    $c=[Management.Automation.Subsystem.Feedback.FeedbackContext]::new('CommandNotFound',$n,$pwd,$e)
    $v=$provider.GetFeedback($c,[Threading.CancellationToken]::None)
    $v.RecommendedActions -join '|'
}
Push-Location $root
try{
    $s=& $runner @opts
    Assert-Match ($s.FuzzyEnabled -and $s.FeedbackEnabled -and $s.FuzzyStatus -eq 'Ready' -and !$s.FuzzyReused) 'new ordered inventory'
    $nonce='zqvxbqiuym'
    Assert-Match ((Read-Advice $nonce) -eq '') 'original empty'
    Set-Alias -Name zqvxbqiuy -Value Get-Date
    Assert-Match ((Read-Advice $nonce) -eq 'zqvxbqiuy') 'new alias'
    Remove-Alias zqvxbqiuy
    Assert-Match ((Read-Advice $nonce) -eq '') 'removed alias'
    function zqvxbqiuy {'live'}
    Assert-Match ((Read-Advice $nonce) -eq 'zqvxbqiuy') 'new function'
    Remove-Item Function:\zqvxbqiuy
    Assert-Match ((Read-Advice $nonce) -eq '') 'removed function'
    Assert-Match ((Read-Advice 'Get-Sevrice') -eq 'Get-Service') 'adjacent transposition'
    Assert-Match ((Read-Advice 'get-chilitem') -eq 'Get-ChildItem') 'case and deletion'
    Assert-Match ($s.FuzzyMatches -eq 7 -and !$s.FeedbackHits -and !$s.FeedbackQueries) 'live queries indexed, no memoized responses'
    $null=Read-Advice 'Get-ChilItem'
    $before=$s.FuzzyMatches
    [IO.File]::WriteAllText("$root\Get-ChilItem.cmd",'@echo test')
    Assert-Match ((Read-Advice 'Get-ChilItem') -eq '.\Get-ChilItem' -and $s.FuzzyMatches -eq $before) 'current directory wins'
    $env:Path="$root\bin;$path0"
    [IO.File]::WriteAllText("$root\bin\zqvfuzzy.exe",'fixture only')
    Assert-Match ((Read-Advice 'zqvfuzz.exe') -eq 'zqvfuzzy.exe' -and $s.FuzzyStatus -eq 'Stale') 'PATH change falls back'
    $env:Path=$path0
    Assert-Match ((Read-Advice 'zqvfuzz.exe') -eq '' -and $s.FuzzyStatus -eq 'Ready') 'restored PATH'
    $before=$s.FuzzyFallbacks
    $null=Read-Advice ('q'*48)
    $null=Read-Advice '非英文命令'
    Assert-Match ($s.FuzzyFallbacks -eq $before+2) 'long and non-ASCII use native path'
    $before=$s.FuzzyMatches
    $env:PSModulePath="$modules0;$root\bin"
    $null=Read-Advice 'Get-Dte'
    Assert-Match ($s.Stale -and $s.FuzzyMatches -eq $before) 'module path invalidation'
    $env:PSModulePath=$modules0
    $result=@(Get-Command -Name Get-Proces -UseFuzzyMatching -FuzzyMinimumDistance 1)
    Assert-Match ($result[0] -is [Management.Automation.CommandInfo]) 'ordinary Get-Command is unchanged'
    & $runner -Undo
    $second=& $runner @opts
    Assert-Match $second.FuzzyReused 'order file reused'
    $slot=Get-ChildItem -LiteralPath (Split-Path $second.IndexFile) -Filter '*.order'|Select-Object -First 1
    & $runner -Undo
    [IO.File]::WriteAllText($slot.FullName,'{')
    $third=& $runner @opts
    Assert-Match (!$third.FuzzyReused -and $third.FuzzyStatus -eq 'Ready') 'corrupt index rebuilt'
    & $runner -Undo
    Assert-Match (!$api.PreCommandLookupAction -and !$api.PostCommandLookupAction -and !$api.CommandNotFoundAction) 'undo removes trial hooks'
}finally{
    & $runner -Undo
    $env:PATH=$path0
    $env:PSModulePath=$modules0
    Pop-Location
}
