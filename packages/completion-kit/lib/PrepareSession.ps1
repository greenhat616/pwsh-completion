#requires -Version 7.6
# Runs in an isolated session. Never install editor bindings or change the
# process environment here. Optional profile data is prepared by a trusted file.
param([hashtable]$Settings,[hashtable]$Prepared)
$ErrorActionPreference='Stop'
$timer=[Diagnostics.Stopwatch]::StartNew()
$entry=Join-Path (Split-Path $PSScriptRoot) 'Try-PowerShell.ps1'
if ($Settings.Directory) {Set-Location -LiteralPath $Settings.Directory}
if ($null -ne $Settings.AutoLoad) { $global:PSModuleAutoLoadingPreference=$Settings.AutoLoad }
$opts=$Settings.Kit
& $entry @opts -Stage Prepare -Prepared $Prepared
$Prepared.HostStartMs=$timer.ElapsedMilliseconds
if ($Settings.WarmNavigation) {
    # Only opt in for a trusted dependency that supports isolated imports.
    try {
        & $entry @opts -Stage Navigation
        # Bind path completion against a known local directory, never the user's project.
        $line="cd '$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($PSScriptRoot))\cd-ex'"
        $null=TabExpansion2 $line ($line.Length-1)
    } catch { $Prepared.NavigationError=$_.Exception.Message }
}
$Prepared.NavigationMs=$timer.ElapsedMilliseconds-$Prepared.HostStartMs
if ($Settings.ExtraScript) {
    try { & $Settings.ExtraScript -Prepared $Prepared -Options $Settings.ExtraOptions }
    catch { $Prepared.ExtraError=$_.Exception.Message }
}
$Prepared.ExtrasMs=$timer.ElapsedMilliseconds-$Prepared.NavigationMs-$Prepared.HostStartMs
# These final probes need only external commands. A module catalog search for
# a missing alias candidate can cost more than the entire host startup.
$global:PSModuleAutoLoadingPreference='None'
$Prepared.SearchPath=$env:PATH
$Prepared.Extensions=$env:PATHEXT
$Prepared.External=@{}
foreach ($name in 'z','zi') {
    $Prepared.External[$name]=[bool]$ExecutionContext.InvokeCommand.GetCommand($name,'Application,ExternalScript')
}
if (!$opts.NoPrompt -and $env:TERM -ne 'dumb') {
    $app=$ExecutionContext.InvokeCommand.GetCommand('starship.exe','Application')
    if ($app) {
        try {
            $init=& $app.Source init powershell --print-full-init | Out-String
            if (!$LASTEXITCODE -and $init) {
                $Prepared.PromptInit=$init
                $Prepared.PromptPath=$app.Source
            }
        } catch { $Prepared.PromptError=$_.Exception.Message }
    }
}
if ($null -eq $Settings.AutoLoad) {
    $ExecutionContext.SessionState.PSVariable.Remove('global:PSModuleAutoLoadingPreference')
} else { $global:PSModuleAutoLoadingPreference=$Settings.AutoLoad }
try {
    Start-CompletionKit -Wait
    if ($Prepared.Connection.Server) {
        $Prepared.HostPID=$Prepared.Connection.Server
    }
} catch {
    $Prepared.HostError=$_.Exception.Message
    Reset-CompletionKit
}
$Prepared.WorkerMs=$timer.ElapsedMilliseconds
$Prepared.Finished=$true
