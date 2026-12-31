#requires -Version 7.6
$ErrorActionPreference='Stop'
$tmp="$PSScriptRoot\lib\StartupIndex.$PID.dll"
try {
    Add-Type -Path "$PSScriptRoot\StartupIndex.cs","$PSScriptRoot\SessionPreparation.cs" -OutputAssembly $tmp -CompilerOptions '/optimize'
    [IO.File]::Move($tmp,"$PSScriptRoot\lib\StartupIndex.dll",$true)
} finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
