#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Install','Smoke','Bench')][string]$Task,
    [string]$Kit = $env:COMPLETION_KIT
)
$ErrorActionPreference = 'Stop'
if (!$Kit) { throw 'Set COMPLETION_KIT to the absolute path of Try-PowerShell.ps1.' }
$entry = Get-Item -LiteralPath $Kit
$lib = Join-Path $entry.DirectoryName 'lib'
if ($entry.Name -ne 'Try-PowerShell.ps1' -or !(Test-Path -LiteralPath "$lib\CarapaceSession.ps1" -PathType Leaf)) {
    throw 'Expected the Try-PowerShell.ps1 entry of a completion kit.'
}
$bin = Join-Path $PSScriptRoot '..\bin\pwsh-completion-host.exe'
$target = Join-Path $lib 'host\pwsh-completion-host.exe'
switch ($Task) {
    'Install' {
        $null = New-Item -ItemType Directory -Path (Split-Path $target) -Force
        Copy-Item -LiteralPath $bin -Destination $target -Force
        foreach ($name in 'SharedCompletion.ps1','ProjectCompletion.ps1') {
            Copy-Item -LiteralPath "$PSScriptRoot\..\packages\completion-host\powershell\$name" -Destination "$lib\host\$name" -Force
        }
        if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $bin).Hash) {
            throw 'Deployed file failed verification.'
        }
        Write-Output "Verified $target"
    }
    'Smoke' {
        & "$PSScriptRoot\Test-Host.ps1" -ZshRoot "$lib\zsh" -Binary $bin
    }
    'Bench' {
        if (!(Test-Path -LiteralPath $bin) -or !(Test-Path -LiteralPath $target) -or
            (Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $bin).Hash) {
            throw 'Run just install before benchmarking to match the local build.'
        }
        foreach ($mode in 'Direct','Shared') {
            $csv = Join-Path $PSScriptRoot "..\bin\$mode-run.csv"
            & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -File "$PSScriptRoot\Measure-Completion.ps1" -Kit $entry.FullName -Mode $mode -Csv $csv
            if ($LASTEXITCODE) { throw "Benchmark failed in $mode mode" }
        }
        $direct = Import-Csv -LiteralPath "$PSScriptRoot\..\bin\Direct-run.csv"
        $shared = Import-Csv -LiteralPath "$PSScriptRoot\..\bin\Shared-run.csv"
        if (Compare-Object $direct $shared -Property Line,Expected,Results) { throw 'Candidate mismatch between modes' }
        Write-Output "Matched $($direct.Count) queries. See bin/Direct-run.csv and bin/Shared-run.csv."
    }
}
