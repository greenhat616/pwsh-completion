#requires -Version 7.6
param([string]$Root = $PSScriptRoot, [string]$Compiler = "$PSScriptRoot\..\..\bin\zsh-lite.exe")
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$work = New-TemporaryFile
$dir = [IO.Directory]::CreateTempSubdirectory('lite-')
try {
    & $Compiler -src "$PSScriptRoot\testdata" -out $dir.FullName
    $rules = Join-Path $dir.FullName 'rules.json'
    & "$Root\Try-Lite.ps1" -CommandName trialtool,npm -Rules $rules -Lazy
    $module = Get-Module ZshLite
    if ((& $module { $script:catalog.Count }) -ne 0) { throw 'Unexpected eager rule conversion' }
    $rejected=$false
    try { Enable-ZshLite missingfixture -Lazy } catch { $rejected=$_.Exception.Message -match 'No extracted rule' }
    if (!$rejected) { throw 'Unexpected registration without a rule' }
    $cases = @{ 'trialtool --ver' = '--verbose'; 'trialtool --format r' = 'raw' }
    foreach ($line in $cases.Keys) {
        $expected = $cases[$line]
        if ((TabExpansion2 $line $line.Length).CompletionMatches.CompletionText -cnotcontains $expected) {
            throw "TabExpansion2 failed on $line"
        }
    }
    Push-Location -LiteralPath $dir.FullName
    try {
        foreach ($target in 'build:old','build:new') {
            $data = @{ scripts = @{ $target = 'never executed' } } | ConvertTo-Json
            [IO.File]::WriteAllText("$dir\package.json", $data)
            $names = @(Get-ZshLiteCompletion -CommandName npm -Before run -Word bu)
            if ($names.Count -ne 1 -or $names[0].CompletionText -cne $target) { throw "Stale npm result for $target" }
        }
    } finally { Pop-Location }
    $null = & "$Root\Pack-Lite.ps1" -Rules $rules -CommandName trialtool -OutFile $work.FullName
    [IO.Compression.ZipFile]::ExtractToDirectory($work.FullName, "$dir\selected")
    $selected = Get-Content -Raw "$dir\selected\dist\rules.json" | ConvertFrom-Json -AsHashtable
    if ($selected.Count -ne 1 -or !$selected.Contains('trialtool')) { throw 'Unexpected selection' }
} finally {
    $work.Delete()
    $dir.Delete($true)
}
