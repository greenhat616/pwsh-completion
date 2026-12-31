#requires -Version 7.6
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$files = Get-ChildItem "$root\scripts","$root\packages" -Recurse -File -Include *.ps1,*.psm1 |
    Where-Object { $_.FullName -notmatch '\\(scratch|cache|dist)\\|\\completion-kit\\lib\\[^\\]+\\' }
foreach ($file in $files) {
    $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors)
    if ($errors) { throw "$file $errors" }
}
$dir = [IO.Directory]::CreateTempSubdirectory('completion packages ')
try {
    foreach ($name in 'completion-host','completion-kit','zsh-lite','command-discovery') {
        [IO.Compression.ZipFile]::ExtractToDirectory("$root\artifacts\$name.zip", "$dir\$name")
    }
    $exe = "$dir\completion-host\pwsh-completion-host.exe"
    $PSNativeCommandUseErrorActionPreference = $false
    & $exe zsh.exe 2>$null
    if ($LASTEXITCODE -ne 1) { throw 'Expected host to reject a relative path' }
    $PSNativeCommandUseErrorActionPreference = $true
    foreach ($name in 'pwsh-completion-host.exe','SharedCompletion.ps1','ProjectCompletion.ps1') {
        if ((Get-FileHash "$dir\completion-host\$name").Hash -ne (Get-FileHash "$dir\completion-kit\lib\host\$name").Hash) {
            throw "Kit and host differ for $name"
        }
    }
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -File "$root\packages\zsh-lite\Test-Lite.ps1" -Root "$dir\zsh-lite" -Compiler "$dir\zsh-lite\zsh-lite.exe"
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -File "$root\packages\completion-kit\Test-Kit.ps1" -Root "$dir\completion-kit"
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -File "$root\packages\completion-kit\Test-Quick.ps1" -Root "$dir\completion-kit"
    # End the process that loaded the DLL before deleting the extraction directory.
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -Command {
        $ErrorActionPreference = 'Stop'
        . $args[1]
        $runner = $args[0]
        try {
            $state = & $runner
            if (!$state.NameCount) { throw 'Empty export index' }
        } finally { & $runner -Undo }
    } -Args "$dir\command-discovery\Try-Shared.ps1","$root\packages\command-discovery\tests\Initialize-TestEnvironment.ps1"
    'All four packages passed smoke tests.'
} finally { $dir.Delete($true) }
