#requires -Version 7.6
# Use a new process for each test so hooks cannot leak between cases.
. "$PSScriptRoot\Initialize-TestEnvironment.ps1"
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function Invoke-Case([string]$File, [string[]]$Options = @()) {
    & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\$File" @Options
}
Invoke-Case Test-Shared.ps1
Invoke-Case Test-Shared.ps1 -Options '-Predict'
Invoke-Case Test-Cache.ps1
Invoke-Case Test-LiveShare.ps1

# Exercise the actual runtime guard on builds with a different feedback implementation.
$runner = "$PSScriptRoot\..\Try-Shared.ps1"
try {
    $null = & $runner -Feedback -CacheDir "$PSScriptRoot\..\scratch\probe-$PID"
} catch {
    if ($_.Exception.GetBaseException().Message -ne 'Unverified General Feedback version. Retry without -Feedback.') { throw }
    if ($ExecutionContext.InvokeCommand.PreCommandLookupAction -or
        $ExecutionContext.InvokeCommand.PostCommandLookupAction -or
        $ExecutionContext.InvokeCommand.CommandNotFoundAction) { throw 'Unexpected hooks after rejection' }
    Write-Warning "PowerShell $($PSVersionTable.PSVersion) rejected the optional feedback integration. Only base mode tested."
    return
} finally {
    & $runner -Undo
}
Invoke-Case Test-Startup.ps1
Invoke-Case Test-Feedback.ps1
Invoke-Case Test-Fuzzy.ps1
Invoke-Case Test-Shared.ps1 -Options '-Fuzzy','-Predict'
