# Called in each disposable child, including the concurrent reader. PowerShell
# expands PSModulePath on startup, even when its parent set a narrower value.
if ($env:PWSH_COMPLETION_TEST_ENVIRONMENT -ne 'live') {
    $env:PSModulePath = Join-Path $PSHOME 'Modules'
    $env:PATH = "$PSHOME;$env:SystemRoot\System32"
}
