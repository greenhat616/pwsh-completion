#requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('All','Format','Check','Test','Vet','Build','Install')]
    [string]$Task = 'All',
    [string]$DeployToKit = $env:COMPLETION_KIT
)
$ErrorActionPreference = 'Stop'
$settings = @{GOWORK='off'; GOTOOLCHAIN='local'; CGO_ENABLED='0'; GOPROXY='off'}
if (!$env:GOCACHE) { $settings.GOCACHE = Join-Path $PSScriptRoot '.cache' }
$old = @{}

function Invoke-GoTool {
    & go.exe @args
    if ($LASTEXITCODE) { throw "go $($args[0]) failed (exit $LASTEXITCODE)" }
}

$install = $Task -eq 'Install' -or ($Task -eq 'All' -and $PSBoundParameters.ContainsKey('DeployToKit'))
if ($install) {
    if (!$DeployToKit) { throw 'Supply the kit entry path via -DeployToKit or COMPLETION_KIT.' }
    $entry = Get-Item -LiteralPath $DeployToKit
    if ($entry.Name -ne 'Try-PowerShell.ps1' -or !(Test-Path -LiteralPath (Join-Path $entry.DirectoryName 'lib\CarapaceSession.ps1'))) {
        throw 'Expected the Try-PowerShell.ps1 entry of a completion kit.'
    }
}

Push-Location -LiteralPath $PSScriptRoot
try {
    foreach ($key in $settings.Keys) {
        $old[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key,$settings[$key])
    }
    if ((Invoke-GoTool env GOOS) -ne 'windows' -or (Invoke-GoTool env GOARCH) -ne 'amd64') {
        throw 'This project targets Windows x64.'
    }
    $verify = $Task -in 'All','Check','Install'
    if ($Task -eq 'Format') { Invoke-GoTool fmt ./... }
    if ($verify) {
        $formatter = Join-Path (Invoke-GoTool env GOROOT) 'bin\gofmt.exe'
        $unformatted = @(& $formatter -l cmd internal)
        if ($LASTEXITCODE -or $unformatted.Count) { throw "Run make fmt to format $unformatted" }
    }
    if ($verify -or $Task -eq 'Vet') { Invoke-GoTool vet -buildvcs=false ./... }
    if ($verify -or $Task -eq 'Test') { Invoke-GoTool test -trimpath -buildvcs=false -count=1 ./... }
    if ($Task -in 'All','Build','Install') {
        $bin = Join-Path $PSScriptRoot 'bin\pwsh-completion-host.exe'
        Invoke-GoTool build -trimpath -buildvcs=false -ldflags '-s -w' -o $bin ./cmd/pwsh-completion-host
        $digest = Get-FileHash -LiteralPath $bin
        if ($install) {
            $destination = Join-Path $entry.DirectoryName 'lib\host'
            $null = New-Item -ItemType Directory -Path $destination -Force
            $target = Join-Path $destination 'pwsh-completion-host.exe'
            Copy-Item -LiteralPath $bin -Destination $target -Force
            if ((Get-FileHash -LiteralPath $target).Hash -ne $digest.Hash) { throw 'Deployed file failed verification.' }
        }
        $digest
    }
} finally {
    Pop-Location
    foreach ($key in $old.Keys) { [Environment]::SetEnvironmentVariable($key,$old[$key]) }
}
