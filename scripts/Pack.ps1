#requires -Version 7.2
[CmdletBinding()]
param([Parameter(Mandatory, Position=0)]
    [ValidateSet('completion-host','zsh-lite','command-discovery','completion-kit')]
    [string]$Name)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dest = [IO.Directory]::CreateDirectory("$root\artifacts")
$target = Join-Path $dest.FullName "$Name.zip"
$temp = "$target.$PID.tmp"
# Include files individually. Local kits can contain executables, command lists and private data.
$files = [ordered]@{ 'README.md' = "packages/$Name/README.md" }
if ($Name -in 'completion-host','completion-kit') {
    $prefix = if ($Name -eq 'completion-kit') { 'lib/host/' } else { '' }
    $files["$($prefix)pwsh-completion-host.exe"] = 'bin/pwsh-completion-host.exe'
    foreach ($file in 'SharedCompletion.ps1','ProjectCompletion.ps1') {
        $files["$prefix$file"] = "packages/completion-host/powershell/$file"
    }
}
switch ($Name) {
    'completion-kit' {
        $files['Update-CompletionIndex.ps1'] = 'packages/completion-kit/Update-CompletionIndex.ps1'
        $files['Try-PowerShell.ps1'] = 'packages/completion-kit/Try-PowerShell.ps1'
        $files['Start-Quick.ps1'] = 'packages/completion-kit/Start-Quick.ps1'
        $files['lib/StartupIndex.dll'] = 'packages/completion-kit/lib/StartupIndex.dll'
        $files['Try-FastLookup.ps1'] = 'packages/completion-kit/Try-FastLookup.ps1'
        foreach ($file in 'CarapaceSession.ps1','CompletionDiscovery.ps1','ComposeCompletion.ps1','Interactive.ps1','PrepareSession.ps1','starship.toml') {
            $files["lib/$file"] = "packages/completion-kit/lib/$file"
        }
    }
    'command-discovery' {
        foreach ($file in 'Try-Shared.ps1','Start-Discovery.ps1','LocalDiscovery.dll') { $files[$file] = "packages/$Name/$file" }
    }
    'zsh-lite' {
        $files['zsh-lite.exe'] = 'bin/zsh-lite.exe'
        foreach ($file in 'Try-Lite.ps1','Pack-Lite.ps1','ZshLite.psm1','Providers.ps1') {
            $files[$file] = "packages/$Name/$file"
        }
    }
}
try {
    $zip = [IO.Compression.ZipFile]::Open($temp, 'Create')
    try {
        foreach ($item in $files.GetEnumerator()) {
            $path = Join-Path $root $item.Value
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $path, $item.Key)
        }
    } finally { $zip.Dispose() }
    [IO.File]::Move($temp, $target, $true)
    Get-FileHash -LiteralPath $target
} finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
