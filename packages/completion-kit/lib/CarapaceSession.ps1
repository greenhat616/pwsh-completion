using namespace System.Management.Automation
using namespace System.IO
# Private helpers, dot-sourced inside the session module. No sockets or system services.
$transport = @{
    Process = $null; Context = ''; Serial = 0; Requests = 0; ComposeRequests = 0; Hits = 0; IndexHits = 0
    Starts = 0; Failures = 0; LastError = ''; RetryAfter = 0L; Recent = @{}
    ZshProcess = $null; ZshKey = ''; ZshStarts = 0; ZshRequests = 0; ZshFallbacks = 0; ZshRetry = 0L; ProjectHits = 0
}
$zshHostPath = Join-Path $kitDir 'host\pwsh-completion-host.exe'
$indexFile = Join-Path (Split-Path $engine) 'static.json'
$staticIndex = if ($mode -ne 'Shared' -and [File]::Exists($indexFile)) {
    [File]::ReadAllText($indexFile) | ConvertFrom-Json -AsHashtable
} else { @{} }

function Close-CompletionProcess($proc) {
    if (!$proc) { return }
    try {
        if (!$proc.HasExited) {
            $proc.StandardInput.Close()
            if (!$proc.WaitForExit(120)) { $proc.Kill($true) }
        }
    } catch {
        if (!$proc.HasExited) { $proc.Kill($true) }
    } finally { $proc.Dispose() }
}

function Stop-ZshWorker {
    $proc = $transport.ZshProcess
    $transport.ZshProcess = $null
    Close-CompletionProcess $proc
}

function Stop-CompletionWorker {
    Stop-ZshWorker
    $proc = $transport.Process
    $transport.Process = $null
    Close-CompletionProcess $proc
}

function Invoke-ZshWorker([string[]]$words, [string]$plugin) {
    $key = if ($plugin) { "$($words[0])|$plugin|$([File]::GetLastWriteTimeUtc($plugin).Ticks)" } else { '' }
    if (!$transport.ZshProcess -or $transport.ZshProcess.HasExited -or $transport.ZshKey -cne $key) {
        Stop-ZshWorker
        $info = New-CompletionProcessInfo
        $info.FileName = $zshHostPath
        $info.ArgumentList.Add("$zshDir\usr\bin\zsh.exe")
        Set-ZshChildEnvironment $info $words[0] $plugin
        $transport.ZshProcess = [Diagnostics.Process]::Start($info)
        $transport.ZshStarts++
        $transport.ZshKey = $key
        $null = $transport.ZshProcess.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    }
    $requestId = ++$transport.Serial
    $request = @{id=$requestId;args=$words} | ConvertTo-Json -Compress -Depth 3
    $transport.ZshProcess.StandardInput.WriteLine($request)
    $read = $transport.ZshProcess.StandardOutput.ReadLineAsync()
    if (!$read.Wait($timeoutMs)) { throw [TimeoutException]::new('Zsh completion timed out') }
    if (!$read.Result) { throw [EndOfStreamException]::new('Zsh host closed its output') }
    $response = $read.Result | ConvertFrom-Json -ErrorAction Stop
    if ($response.id -ne $requestId -or $response.error -or $response.version -ne 'zsh-host/1') {
        throw [InvalidDataException]::new('Invalid Zsh response')
    }
    $transport.ZshRequests++
    return $response
}

function New-CompletionProcessInfo {
    $info = [Diagnostics.ProcessStartInfo]::new($engine)
    $info.WorkingDirectory = $PWD.ProviderPath
    $info.Environment['CARAPACE_SHELL'] = 'powershell'
    # Nested completers (docker -> docker-compose, etc.) resolve carapace by name.
    $info.Environment['PATH'] = [Path]::GetDirectoryName($engine) + [Path]::PathSeparator + $info.Environment['PATH']
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.StandardInputEncoding = $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $info
}

function Read-CompletionReply($id) {
    $task = $transport.Process.StandardOutput.ReadLineAsync()
    if (!$task.Wait($timeoutMs)) { throw [TimeoutException]::new('MCP request timed out') }
    if (!$task.Result) { throw [IO.EndOfStreamException]::new('MCP closed stdout') }
    $reply = $task.Result | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($reply.id -ne $id -or $reply.error -or $reply.result.isError) { throw 'MCP request failed' }
    $reply.result
}

function Start-CompletionWorker {
    $info = New-CompletionProcessInfo
    $info.ArgumentList.Add('--mcp')
    $transport.Process = [Diagnostics.Process]::Start($info)
    $transport.Starts++
    # Drain the error stream without retaining arbitrary CLI diagnostics.
    $null = $transport.Process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    $writer = $transport.Process.StandardInput
    $writer.WriteLine('{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"pwsh-completion","version":"1"}}}')
    $null = Read-CompletionReply 0
    $writer.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
}

function Invoke-DirectCompletion([string[]]$words, [string]$bridge, [string]$plugin) {
    $info = New-CompletionProcessInfo
    if ($bridge -eq 'zsh') { Set-ZshChildEnvironment $info $words[0] $plugin }
    $target = $words[0]
    if ($bridge) { $target += "/$bridge" }
    $info.ArgumentList.Add($target)
    $info.ArgumentList.Add('export')
    foreach ($arg in $words) { $info.ArgumentList.Add($arg) }
    Invoke-CompletionProcess $info
}

function Invoke-CompletionProcess([Diagnostics.ProcessStartInfo]$info, [int]$limit = $timeoutMs, [switch]$ReadDiagnostic) {
    $proc = [Diagnostics.Process]::Start($info)
    try {
        $proc.StandardInput.Close()
        if ($ReadDiagnostic) { $diagnostic = $proc.StandardError.ReadToEndAsync() }
        else { $null = $proc.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null) }
        $read = $proc.StandardOutput.ReadToEndAsync()
        if (!$proc.WaitForExit($limit)) {
            $proc.Kill($true)
            throw [TimeoutException]::new('Completion timed out')
        }
        if ($proc.ExitCode -or !$read.Wait(200)) { throw 'Completion process failed' }
        if ($ReadDiagnostic -and !$read.Result.Trim() -and $diagnostic.Wait(200)) { return $diagnostic.Result }
        $read.Result
    } finally { $proc.Dispose() }
}

function Get-SessionCompletion([string[]]$words, [string]$bridge, [string]$plugin) {
    if ($PWD.Provider.Name -ne 'FileSystem') { return }
    # A cached or explicitly imported route can outlive the files on disk.
    if ($bridge -eq 'zsh' -and !(Test-TrialZshRuntime)) { return }
    # The shell bridge sends a line to a pseudo-terminal. Keep metacharacters,
    # control keys, expressions and ambiguous whitespace out of its input.
    if ($bridge -in 'zsh','bash','fish') {
        foreach ($token in $words) {
            if ($token -cmatch '[^\p{L}\p{N}_+./:@,=%-]') { return }
        }
    }
    # Invalidate cached values on cwd changes. A shared Zsh can change cwd in place.
    $hash = [HashCode]::new()
    $dir = $PWD.ProviderPath
    foreach ($pair in [Environment]::GetEnvironmentVariables().GetEnumerator()) {
        $hash.Add([string]$pair.Key)
        $hash.Add([string]$pair.Value)
    }
    $context = $hash.ToHashCode()
    if ($context -ne $transport.Context -or $dir -cne $transport.Dir) {
        Stop-CompletionWorker
        if ($mode -eq 'Shared' -and $context -ne $transport.Context) { $shared.Identity='' }
        $transport.Dir = $dir
        $transport.Context = $context
        $transport.Recent.Clear()
    }
    $now = [Environment]::TickCount64
    if ($mode -ne 'Shared') {
        $key = $bridge + ':' + $plugin + ':' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($words -join [char]0))))
        $hit = $transport.Recent[$key]
        if ($hit -and $hit.Until -gt $now) { $transport.Hits++; return $hit.Value }
    }
    if (!$shared.Priming) { $transport.Requests++ }
    try {
        $reply = $null
        if ($mode -ne 'Direct' -and $bridge -eq 'zsh' -and $now -ge $transport.ZshRetry -and [File]::Exists($zshHostPath)) {
            try {
                if ($mode -eq 'Shared' -and $PWD.ProviderPath -match '^[a-z]:\\') {
                    $reply = Invoke-SharedCompletion $words $plugin
                } else { $reply = Invoke-ZshWorker $words $plugin }
            } catch {
                if ($shared.Priming) { throw }
                if ($mode -eq 'Shared') {
                    $shared.Error=$_.Exception.GetType().Name
                    Close-SharedCompletion
                }
                Stop-ZshWorker
                $transport.ZshRetry = if ($mode -eq 'Shared' -and $_.Exception -is [IO.IOException]) { 0 } else { [Environment]::TickCount64 + 10000 }
                if ($_.Exception -is [TimeoutException]) { throw }
                $transport.ZshFallbacks++
                $transport.LastError = 'Zsh host failed, switched to direct export'
            }
        }
        if (!$reply -and $shared.Priming) {return}
        if (!$reply -and $mode -eq 'Shared' -and $bridge -ne 'zsh' -and $now -ge $transport.RetryAfter -and
            $PWD.ProviderPath -match '^[a-z]:\\' -and [File]::Exists($zshHostPath) -and (Test-TrialZshRuntime)) {
            try {
                $reply = Invoke-SharedCompletion $words '' -Carapace -ProviderBridge $bridge
            } catch {
                Close-SharedCompletion
                $transport.RetryAfter = [Environment]::TickCount64 + 2000
                if ($_.Exception -is [TimeoutException]) { throw }
                $transport.Failures++
                $transport.LastError = 'Shared MCP failed, switched to direct export'
            }
        }
        if (!$reply -and $mode -eq 'Mcp' -and $bridge -ne 'zsh' -and $now -ge $transport.RetryAfter) {
            try {
                if (!$transport.Process -or $transport.Process.HasExited) {
                    Stop-CompletionWorker
                    Start-CompletionWorker
                }
                $id = ++$transport.Serial
                $arguments = @{args=$words}
                if ($bridge) { $arguments.bridge = $bridge }
                $message = @{jsonrpc='2.0'; id=$id; method='tools/call'; params=@{
                    name='complete_command'; arguments=$arguments
                }} | ConvertTo-Json -Depth 6 -Compress
                $transport.Process.StandardInput.WriteLine($message)
                $raw = (Read-CompletionReply $id).content[0].text
            } catch {
                Stop-CompletionWorker
                $transport.RetryAfter = [Environment]::TickCount64 + 10000
                if ($_.Exception -is [TimeoutException]) { throw }
                $transport.Failures++
                $transport.LastError = 'MCP failed, switched to direct export'
                $raw = Invoke-DirectCompletion $words $bridge
            }
        } elseif (!$reply) {
            $raw = Invoke-DirectCompletion $words $bridge $plugin
        }
        if (!$reply) { $reply = $raw | ConvertFrom-Json -ErrorAction Stop }
        if (!$reply.version) { throw 'Missing completion payload' }
        if ($transport.Recent.Count -ge 48) { $transport.Recent.Clear() }
        if ($mode -ne 'Shared' -and !$shared.Priming -and $reply.values.Count -and $reply.values.Count -le 500 -and !$reply.messages.Count) {
            $transport.Recent[$key] = @{ Until=[Environment]::TickCount64 + 1500; Value=$reply }
        }
        $reply
    } catch {
        $transport.Failures++
        $transport.LastError = $_.Exception.GetType().Name
        return
    }
}

function Get-IndexedCompletion([string[]]$before, [string]$word) {
    if (!$staticIndex.Count -and [File]::Exists($indexFile)) {
        $script:staticIndex=[File]::ReadAllText($indexFile) | ConvertFrom-Json -AsHashtable
    }
    $line = ($before -join ' ') + ' '
    $head = ''
    if ($word -cmatch '^(--[\w-]+=)(.*)$') {
        $head = $Matches[1]
        $line += $head.TrimEnd('=') + ' '
        $word = $Matches[2]
    } elseif ($word.StartsWith('--')) {
        $line += '--'
    } elseif ($word.StartsWith('-')) { return }
    $pool = $staticIndex[$line]
    if (!$pool) { return }
    $transport.IndexHits++
    foreach ($entry in $pool.GetEnumerator()) {
        if ($entry.Key.StartsWith($word,[StringComparison]::Ordinal)) {
            $tip = if ($entry.Value) { $entry.Value } else { $entry.Key }
            [CompletionResult]::new($head+$entry.Key,$entry.Key,'ParameterValue',$tip)
        }
    }
}

Set-Item Function:global:Get-CompletionKitStatus -Value {
    $worker = $transport.Process
    $zWorker = $transport.ZshProcess
    $zshAvailable = Test-TrialZshRuntime
    if ($mode -eq 'Shared' -and $shared.Stream) {
        try { $null=Confirm-SharedConnection 0 } catch { $shared.Error=$_.Exception.GetType().Name; Close-SharedCompletion }
    }
    [pscustomobject]@{
        StartupPending=$false; StartupStage='Ready'; StartupTimings=$startup.Timings; StartupError=$startup.Error
        Mode=$mode; SharedMcpRequests=[int]$shared.McpRequests; WorkerPID=if ($shared.WorkerPID) { $shared.WorkerPID } elseif ($worker -and !$worker.HasExited) { $worker.Id }
        Starts=$transport.Starts; Requests=$transport.Requests; ComposeRequests=$transport.ComposeRequests
        SharedIndexHits=[int]$shared.IndexHits; SharedCacheHits=[int]$shared.CacheHits
        LastSource=$shared.Source; LastCacheHit=$shared.LastHit; IndexGeneration=$shared.Generation
        StaticGroups=if($shared.Groups){$shared.Groups}else{$staticIndex.Count}; StaticHits=$transport.IndexHits; CacheHits=$transport.Hits
        Failures=$transport.Failures; LastError=$transport.LastError; TimeoutMs=$timeoutMs
        ZshReady=$zshAvailable; ZshMissing=$discovery.ZshMissing -join ', '
        ZshHostPID=if ($shared.Server) { $shared.Server } elseif ($zWorker -and !$zWorker.HasExited) { $zWorker.Id }
        SharedStarts=$shared.NewHosts; SharedJoins=$shared.Joins; SharedError=$shared.Error
        LastHostUs=$shared.HostUs; LastZleUs=$shared.ZleUs; SharedProbes=[int]$shared.Probes
        ProjectHits=$transport.ProjectHits
        ZshHostAvailable=[File]::Exists($zshHostPath); ZshStarts=$transport.ZshStarts
        ZshRequests=$transport.ZshRequests; ZshFallbacks=$transport.ZshFallbacks
        DirectoryModule=[bool](Get-Module cd-extras); PSFzf=[bool](Get-Module PSFzf)
        Predictor=[bool](Get-Module CompletionPredictor); Prompt=(Get-Command prompt).ModuleName
        Zoxide=(Test-Path Function:\__zoxide_hook); Mise=(Test-Path Function:\_mise_hook)
    }
}
Set-Item Function:global:Reset-CompletionKit -Value {
    Close-SharedCompletion
    $shared.Identity=''
    $shared.Error=''
    Stop-CompletionWorker
    $transport.Recent.Clear()
    $transport.RetryAfter = 0L
    $transport.ZshRetry = 0L
    $transport.LastError = ''
    $cache.Clear()
    $valueHints.Clear()
    $discovery.Cache.Clear()
    $discovery.InstallCache.Clear()
    $discovery.Bundles.Clear()
    $discovery.Catalog = $null
    $discovery.ZshNames = $null
    $script:staticIndex=@{}
    if ($mode -ne 'Shared' -and [File]::Exists($indexFile)) {
        $script:staticIndex = [File]::ReadAllText($indexFile) | ConvertFrom-Json -AsHashtable
    }
}
