#requires -Version 7.6
using namespace System.Management.Automation
using namespace System.IO

# In a fresh window, keep only a data reader on the first-prompt path.
[CmdletBinding()]
param(
    [string]$Selection, [scriptblock]$OnReady, [string]$PrepareScript, [hashtable]$PrepareOptions, [switch]$WarmNavigation,
    [ValidateRange(100,10000)][int]$CompletionTimeoutMs=1800,
    [switch]$NoPrompt, [switch]$NoPredictor, [switch]$NoFzf
)
$ErrorActionPreference='Stop'
if (Test-Path Function:\Start-CompletionKit) { throw 'Use a fresh window for staged startup.' }
$lib="$PSScriptRoot\lib"
$entry="$PSScriptRoot\Try-PowerShell.ps1"
$settings=@{Lazy=$true; CarapaceMode='Shared'; CompletionTimeoutMs=$CompletionTimeoutMs
    NoPrompt=$NoPrompt; NoPredictor=$NoPredictor; NoFzf=$NoFzf}
$null=[Reflection.Assembly]::LoadFrom("$lib\StartupIndex.dll")
$index=[CompletionKit.StartupIndex]::new("$lib\carapace",$Selection)

$preparation=@{
    Kit=$settings; ExtraScript=$PrepareScript; ExtraOptions=$PrepareOptions; WarmNavigation=[bool]$WarmNavigation
    AutoLoad=$ExecutionContext.SessionState.PSVariable.GetValue('PSModuleAutoLoadingPreference')
    Directory=if ($PWD.Provider.Name -eq 'FileSystem') {$PWD.ProviderPath}
}
$null=New-Module -Name CompletionBootstrap -ArgumentList $lib,$entry,$settings,$index,$OnReady,$preparation -ScriptBlock {
    param($lib,$entry,$settings,$index,$ready,$preparation)
    $state=@{Busy=$false;Done=$false;Hits=0;Misses=0;Step='Preparing';Timings=@{}}
    . "$lib\host\ProjectCompletion.ps1"
    function ConvertTo-TrialArgument([string]$value) {
        if ($value -cmatch '^[\p{L}\p{N}_.:/\\+=@~-]+$' -and $value[0] -ne '@') { return $value }
        "'" + [Language.CodeGeneration]::EscapeSingleQuotedStringContent($value) + "'"
    }

    function Stop-Bootstrap {
        if ($state.Id) {
            Unregister-Event -SubscriptionId $state.Id -Force -ErrorAction Ignore
            $state.Id=$null
        }
        if ($state.Worker) { $state.Worker.Dispose(); $state.Worker=$null }
        if ($state.Data) { [CompletionKit.SessionPreparation]::Release($state.Data); $state.Data=$null }
        if (!$state.Done) { $index.Dispose(); $state.Done=$true }
    }

    function Invoke-StartupStep([switch]$Wait) {
        if ($state.Done -or $state.Busy -or $state.Failed) {return}
        if (!$Wait -and ![Console]::IsInputRedirected) {
            try { if ([Console]::KeyAvailable) {return} } catch [InvalidOperationException] {}
        }
        $state.Busy=$true
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $step=$state.Step
        try {
            if ($step -eq 'Preparing') {
                if (!$Wait -and !$state.Worker.IsCompleted) {return}
                $data=$state.Worker.Take()
                $state.Worker=$null
                $state.Data=$data
                $data.Timings=$state.Timings
                foreach ($field in 'WorkerMs','HostStartMs','NavigationMs','ExtrasMs') {
                    $state.Timings[$field]=$data[$field]
                }
                $data.Error=(@($data.HostError,$data.ExtraError,$data.PromptError,$data.NavigationError) -ne $null) -join ' '
                $state.Step='Navigation'
                return
            }
            switch ($step) {
                'Navigation' {
                    & $entry @settings -Stage Navigation
                    $state.Step='Editor'
                }
                'Editor' {
                    & $entry @settings -Stage Editor -Prepared $state.Data
                    $state.Step='Extras'
                }
                'Extras' {
                    if ($ready) { & $ready $state.Data }
                    $state.Step='Activate'
                }
                'Activate' {
                    & $entry @settings -Stage Activate -Prepared $state.Data
                    Stop-Bootstrap
                }
            }
        } catch {
            $state.Error=$_.Exception.Message
            $state.Failed=$true
            if ($state.Data) { [CompletionKit.SessionPreparation]::Release($state.Data); $state.Data=$null }
            if ($state.Id) {
                Unregister-Event -SubscriptionId $state.Id -Force -ErrorAction Ignore
                $state.Id=$null
            }
            if ($Wait) {throw}
            Write-Warning "Completion startup stopped at $step. $($state.Error)"
        } finally {
            if ($step -ne 'Preparing') { $state.Timings[$step]=$timer.ElapsedMilliseconds }
            $state.Busy=$false
        }
    }
    Set-Item Function:global:Reset-CompletionKit -Value { Stop-Bootstrap }
    Set-Item Function:global:Get-CompletionKitStatus -Value {
        [pscustomobject]@{
            Mode='Shared'; StartupPending=!$state.Done -and !$state.Failed; StartupHits=$state.Hits
            StartupStage=$state.Step; StartupTimings=$state.Timings; StartupError=$state.Error
            ZshReady=$false; StartupMisses=$state.Misses
        }
    }
    Set-Item Function:global:Start-CompletionKit -Value {
        param([switch]$Wait,[string[]]$Warmup,[switch]$ConnectOnly,[int]$IdleSubscription)
        if ($state.Done -or $state.Busy -or ($IdleSubscription -and $IdleSubscription -ne $state.Id)) {return}
        if ($Wait -or $Warmup) {
            if ($state.Failed) {throw $state.Error}
            while (!$state.Done) { Invoke-StartupStep -Wait }
            Start-CompletionKit -Wait:$Wait -Warmup $Warmup
        } else {
            # One caller-only action per idle event. Never wait for the worker.
            Invoke-StartupStep
        }
    }

    Register-ArgumentCompleter -NativeFallback -ScriptBlock {
        param($wordToComplete,$commandAst,$cursorPosition)
        if ($state.Done -or $state.Busy) {return}
        $argv=[CompletionKit.StartupIndex]::Arguments($commandAst,$cursorPosition)
        if ($state.Priming) {
            # Bind the typed reader too. A single dash never probes a bridge.
            $empty=[string[]]@('')
            $null=$index.Match($empty,'-',$ExecutionContext.InvokeCommand)
            $null=Get-ProjectMatches $empty ''
            return
        }
        if (!$argv) {return}
        $word=[string]$wordToComplete
        try {
            if ($argv[0] -in 'make','docker','docker-compose','npm','pnpm','yarn' -or
                ($argv[0] -eq 'git' -and $argv.Count -gt 1)) {
                $results=@(Get-ProjectMatches $argv $word)
                if ($results.Count) { $state.Hits++;return $results }
            }
            $results=$index.Match($argv,$word,$ExecutionContext.InvokeCommand)
            if ($results.Count) { $state.Hits++;return $results }
        } catch { Write-Verbose "Startup index miss. $($_.Exception.Message)" }
        # Let PowerShell fall back normally. Never start an import inside Tab.
        $state.Misses++
    }

    # Before cd-extras registers its own path handlers, expand common relative
    # abbreviations using a bounded walk. Leave provider syntax to PowerShell.
    function Get-StartupDirectory([string]$word) {
        if (!$word -or $PWD.Provider.Name -ne 'FileSystem' -or
            $word -notmatch '^(?:\.[/\\])?[\p{L}\p{N}_.-]+(?:[/\\][\p{L}\p{N}_.-]+){0,7}[/\\]?$') {return}
        $root=$PWD.ProviderPath
        $paths=@($root)
        $parts=($word -replace '^\.[/\\]','') -split '[/\\]'
        $budget=2048
        foreach ($part in $parts) {
            if ($part -in '.','..') {return}
            $next=[Collections.Generic.List[string]]::new()
            foreach ($dir in $paths) {
                try {
                    foreach ($path in [IO.Directory]::EnumerateDirectories($dir, "$part*")) {
                        if (--$budget -le 0) {return}
                        $info=[IO.DirectoryInfo]::new($path)
                        if ($info.Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Hidden)) {continue}
                        $next.Add($path)
                        if ($next.Count -ge 80) {break}
                    }
                } catch [IO.IOException] {} catch [UnauthorizedAccessException] {}
                if ($next.Count -ge 80) {break}
            }
            if (!$next.Count) {return}
            $paths=$next
        }
        foreach ($path in $paths) {
            $relative='.\'+[IO.Path]::GetRelativePath($root,$path)+'\'
            [Management.Automation.CompletionResult]::new((ConvertTo-TrialArgument $relative),[IO.Path]::GetFileName($path),'ProviderContainer',$path)
        }
    }

    if (!(Get-Module cd-extras)) {
        Register-ArgumentCompleter -CommandName Set-Location,Push-Location -ParameterName Path -ScriptBlock {
            param($commandName,$parameterName,$wordToComplete)
            Get-StartupDirectory $wordToComplete
        }
    }
    $prior=@($ExecutionContext.Events.Subscribers.SubscriptionId)
    Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -SupportEvent -Action {
        try { Start-CompletionKit -IdleSubscription $EventSubscriber.SubscriptionId }
        catch { Write-Warning "Completion startup failed. $($_.Exception.Message)" }
    }
    foreach ($s in $ExecutionContext.Events.Subscribers) {
        if ($s.SourceIdentifier -eq 'PowerShell.OnIdle' -and $s.SubscriptionId -notin $prior) {
            $state.Id=$s.SubscriptionId
            break
        }
    }
    # Warm up the native binder with a synthetic absolute path. This branch
    # cannot resolve an external program or read data from the current project.
    $state.Priming=$true
    try {
        $line="& '$([Language.CodeGeneration]::EscapeSingleQuotedStringContent($PSHOME))\pwsh-completion-probe.exe' --"
        $null=TabExpansion2 $line $line.Length
    } finally { $state.Priming=$false }
    $helper="$lib\PrepareSession.ps1"
    $state.Worker=[CompletionKit.SessionPreparation]::new($helper,$preparation)
    Export-ModuleMember -Function @()
}
