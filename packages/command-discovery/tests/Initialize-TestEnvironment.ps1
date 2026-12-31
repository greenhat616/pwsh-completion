# Called in each disposable child, including the concurrent reader. PowerShell
# expands PSModulePath on startup, even when its parent set a narrower value.
if ($env:PWSH_COMPLETION_TEST_ENVIRONMENT -ne 'live') {
    # Even PSHOME can change when a runner materializes files on first access.
    # Import test dependencies first, then watch only disposable module files.
    $ErrorActionPreference = 'Stop'
    Import-Module Microsoft.PowerShell.Management,Microsoft.PowerShell.Utility,Microsoft.PowerShell.Security
    if (!$env:PWSH_COMPLETION_FIXTURE_MODULES) {
        $fixture = Join-Path $PSScriptRoot "..\scratch\modules-$([guid]::NewGuid().ToString('N'))"
        $null = [IO.Directory]::CreateDirectory("$fixture\LookupExample")
        [IO.File]::WriteAllText("$fixture\LookupExample\LookupExample.psm1", "function Get-LookupExample { 'sample' }")
        $env:PWSH_COMPLETION_FIXTURE_MODULES = [IO.Path]::GetFullPath($fixture)
    }
    $env:PSModulePath = $env:PWSH_COMPLETION_FIXTURE_MODULES
    $env:PATH = "$PSHOME;$env:SystemRoot\System32"
}
