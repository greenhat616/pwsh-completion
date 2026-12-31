# Session-only bindings. Keep Windows navigation and Ctrl+R intact.
$savedExit = $global:LASTEXITCODE
try {
    # These are probes for installed applications or already imported commands.
    # Do not search the module catalog for a missing executable.
    function Find-InteractiveCommand([string]$Name, [switch]$Application) {
        $vars = $ExecutionContext.SessionState.PSVariable
        $limitSearch = $Lazy -and !$vars.Get('global:PSModuleAutoLoadingPreference')
        try {
            if ($limitSearch) { $global:PSModuleAutoLoadingPreference = 'None' }
            if (!$Application -and $Prepared.External -and $Prepared.External.ContainsKey($Name) -and
                $env:PATH -ceq $Prepared.SearchPath -and $env:PATHEXT -ceq $Prepared.Extensions) {
                # Keep live aliases and functions authoritative even during startup.
                return $Prepared.External[$Name] -or [bool]$ExecutionContext.InvokeCommand.GetCommand(
                    $Name,'Alias,Function,Filter,Cmdlet,Configuration')
            }
            if ($Application) {
                $ExecutionContext.InvokeCommand.GetCommand($Name, [System.Management.Automation.CommandTypes]::Application)
            } else {
                Get-Command $Name -ListImported -ErrorAction Ignore
            }
        } finally {
            if ($limitSearch) { $vars.Remove('global:PSModuleAutoLoadingPreference') }
        }
    }
    $fzfAvailable = !$NoFzf -and (Find-InteractiveCommand fzf.exe -Application)
    if ($fzfAvailable) {
        try {
            $manifest = Join-Path $lib 'PSFzf\PSFzf.psd1'
            Set-Item Function:global:Initialize-CompletionFzf -Value {
                $module = Get-Module PSFzf | Select-Object -First 1
                if (!$module) {
                    $vars = $ExecutionContext.SessionState.PSVariable
                    $limitSearch = $Lazy -and !$vars.Get('global:PSModuleAutoLoadingPreference')
                    try {
                        # PSFzf probes optional commands during import as well.
                        if ($limitSearch) { $global:PSModuleAutoLoadingPreference = 'None' }
                        $module = Import-Module $manifest -Global -PassThru -Function Invoke-Fzf,Set-PsFzfOption -ArgumentList 'Ctrl+t','Alt+r','','Alt+a' -ErrorAction Stop
                    } finally {
                        if ($limitSearch) { $vars.Remove('global:PSModuleAutoLoadingPreference') }
                    }
                }
                $module
            }.GetNewClosure()
            if ($Lazy -and !(Get-Module PSFzf)) {
                # The first key both imports PSFzf and runs its original action.
                # PSFzf installs the regular handlers on import.
                Set-PSReadLineKeyHandler -Chord Ctrl+t -BriefDescription 'FzfProvider' -ScriptBlock {
                    & (Initialize-CompletionFzf) { Invoke-FzfPsReadlineHandlerProvider }
                }
                Set-PSReadLineKeyHandler -Chord Alt+r -BriefDescription 'FzfHistory' -ScriptBlock {
                    & (Initialize-CompletionFzf) { Invoke-FzfPsReadlineHandlerHistory }
                }
                Set-PSReadLineKeyHandler -Chord Alt+a -BriefDescription 'FzfHistoryArgs' -ScriptBlock {
                    & (Initialize-CompletionFzf) { Invoke-FzfPsReadlineHandlerHistoryArgs }
                }
            } else { $null = Initialize-CompletionFzf }
            # Keep the line being edited intact when changing directories.
            Set-PSReadLineKeyHandler -Chord Alt+c -BriefDescription 'ChooseDirectory' -ScriptBlock {
                $chosen = & fzf.exe --walker=dir --scheme=path --height=60% --layout=reverse --prompt='cd> '
                if ($chosen -and (Test-Path -LiteralPath $chosen -PathType Container)) {
                    Set-LocationEx -LiteralPath $chosen
                }
                [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
            }
            Set-PSReadLineKeyHandler -Chord F4 -BriefDescription 'FindCompletion' -ScriptBlock {
                $line = $null; $pos = 0
                [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line,[ref]$pos)
                $completion = TabExpansion2 $line $pos
                if (!$completion.CompletionMatches.Count) { return }
                $index = 0
                $rows = foreach ($item in $completion.CompletionMatches) {
                    $tip = $item.ToolTip -replace '[\x00-\x1f]+',' '
                    "$index  $($item.ListItemText)    $tip"
                    $index++
                }
                $null = Initialize-CompletionFzf
                $chosen = $rows | Invoke-Fzf -Prompt 'complete> '
                if ($chosen -match '^(\d+)  ') {
                    $value = $completion.CompletionMatches[[int]$Matches[1]].CompletionText
                    [Microsoft.PowerShell.PSConsoleReadLine]::Replace($completion.ReplacementIndex,$completion.ReplacementLength,$value)
                }
                [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
            }
        } catch { Write-Warning "PSFzf 未加载。$($_.Exception.Message)" }
    }
    if (!$NoPredictor) {
        try {
            if (!(Get-Module CompletionPredictor)) {
                Import-Module (Join-Path $lib 'CompletionPredictor\CompletionPredictor.psd1') -Global -ErrorAction Stop
            }
            if (![Console]::IsOutputRedirected) {
                Set-PSReadLineOption -PredictionSource HistoryAndPlugin -PredictionViewStyle InlineView -ErrorAction Stop
            }
        } catch { Write-Warning "实时预测不可用，仍可按 Tab。$($_.Exception.Message)" }
    }

    # cd-extras already provides per-session frequency and recency ranking.
    if (!$EnableZoxide -and !(Find-InteractiveCommand z)) {
        Set-Alias -Name z -Value Set-FrecentLocation -Scope Global
    }
    if (!$EnableZoxide -and ($fzfAvailable -or (Get-Module PSFzf)) -and !(Find-InteractiveCommand zi)) {
        function global:Select-FrecentDirectory {
            param([Parameter(ValueFromRemainingArguments)][string[]]$Terms)
            $paths = @(Get-FrecentLocation -First 100 -Terms $Terms | ForEach-Object { $_.Path })
            if (!$paths.Count) { Write-Host '本窗口还没有匹配的目录记录。'; return }
            if (!(Get-Module PSFzf)) { $null = Initialize-CompletionFzf }
            $selected = $paths | Invoke-Fzf -NoSort -Prompt 'jump> '
            if ($selected -and $selected -in $paths) { Set-LocationEx -LiteralPath $selected }
        }
        Set-Alias -Name zi -Value Select-FrecentDirectory -Scope Global
    }

    # Git Bash is explicit on Windows, so this never starts an implicit WSL session.
    $bash = if ($env:SCOOP) { Join-Path $env:SCOOP 'apps\git\current\bin\bash.exe' }
    if (!$bash -or !(Test-Path -LiteralPath $bash -PathType Leaf)) {
        $bash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
    }
    if (Test-Path -LiteralPath $bash -PathType Leaf) {
        $quotedBash = [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($bash)
        Set-PSReadLineKeyHandler -Chord Alt+b -BriefDescription 'WrapInGitBash' -ScriptBlock {
            $line = $null; $pos = 0
            [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line,[ref]$pos)
            if ([string]::IsNullOrWhiteSpace($line)) { return }
            $quoted = [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($line)
            [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $line.Length, "& '$quotedBash' -c '$quoted'")
        }.GetNewClosure()
    }

    if (!$NoPrompt -and $env:TERM -ne 'dumb' -and (Get-Command prompt).ModuleName -ne 'starship') {
        $starship = Find-InteractiveCommand starship.exe -Application
        if ($starship) {
            try {
                if (!$env:STARSHIP_CONFIG -or !(Test-Path -LiteralPath $env:STARSHIP_CONFIG -PathType Leaf)) {
                    $env:STARSHIP_CONFIG = Join-Path $lib 'starship.toml'
                }
                if ($Stage -eq 'Editor') {
                    if ($Prepared.PromptPath -eq $starship.Source -and $Prepared.PromptInit) {
                        & ([scriptblock]::Create($Prepared.PromptInit))
                    }
                } else {
                    $init = & $starship.Source init powershell --print-full-init | Out-String
                    if (!$LASTEXITCODE -and $init) { & ([scriptblock]::Create($init)) }
                }
            } catch { Write-Warning "Starship 未加载。$($_.Exception.Message)" }
        }
    }
    # Both hooks are opt-in. Zoxide remembers locations and mise can change the active tools.
    if ($EnableZoxide -and !(Test-Path Function:\__zoxide_hook)) {
        $zoDir = Join-Path $lib 'zoxide'
        if ($zoDir -notin $env:PATH.Split(';')) { $env:PATH = "$zoDir;" + $env:PATH }
        $init = & (Join-Path $zoDir 'zoxide.exe') init powershell | Out-String
        if (!$LASTEXITCODE -and $init) { . ([scriptblock]::Create($init)) }
    }
    if ($EnableMise -and !(Test-Path Function:\_mise_hook)) {
        $miseDir = Join-Path $lib 'mise\bin'
        if ($miseDir -notin $env:PATH.Split(';')) { $env:PATH = "$miseDir;" + $env:PATH }
        $init = & (Join-Path $miseDir 'mise.exe') activate pwsh | Out-String
        if (!$LASTEXITCODE -and $init) { . ([scriptblock]::Create($init)) }
    }
} finally { $global:LASTEXITCODE = $savedExit }
