#requires -Version 7.6
$ErrorActionPreference='Stop'
$out=Join-Path $PSScriptRoot 'LocalDiscovery.dll'
$temp=Join-Path $PSScriptRoot "LocalDiscovery.$PID.dll"
try {
    Add-Type -Path "$PSScriptRoot\Trial.cs","$PSScriptRoot\Feedback.cs","$PSScriptRoot\Fuzzy.cs" -OutputAssembly $temp -CompilerOptions '/optimize'
    [IO.File]::Move($temp,$out,$true)
} finally {
    if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
}
